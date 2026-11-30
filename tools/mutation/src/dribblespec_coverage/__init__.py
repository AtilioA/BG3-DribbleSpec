"""dribblespec-coverage: line coverage of a DribbleSpec test suite over a whole BG3SE mod."""

import argparse
import json
import sys
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from .instrument import SourceError, instrument

CONTEXTS = ("server", "client")  # also the run order
DATA = "DribbleSpecCoverage"
FLAG = f"{DATA}/active.json"


class ConfigError(Exception):
    pass


@dataclass
class Config:
    mod: Path
    modTable: str
    lua_root: Path
    include: list[str]
    exclude: list[str]
    testFilter: dict
    contexts: list[str]


def _globs(data: dict, key: str, default: list[str], path: Path) -> list[str]:
    value = data.get(key, default)
    if not isinstance(value, list) or not all(isinstance(g, str) and g for g in value):
        raise ConfigError(f"{path}: '{key}' must be a list of globs")
    return value


def load_config(path: Path, context: str | None = None) -> Config:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ConfigError(f"{path}: config must be an object")
    if any(k in data for k in ("include", "files", "testFilter", "ignoreCalls")):
        raise ConfigError(f"{path}: legacy flat configuration is not supported")
    if not isinstance(data.get("mod"), str) or not data["mod"]:
        raise ConfigError(f"{path}: 'mod' must be a non-empty path to the Mods/<Folder> directory")
    mod = (path.parent / data["mod"]).resolve()
    se_config = mod / "ScriptExtender" / "Config.json"
    if not se_config.is_file():
        raise ConfigError(f"{path}: {se_config} not found; 'mod' must point at the Mods/<Folder> directory")
    try:
        mod_table = json.loads(se_config.read_text(encoding="utf-8-sig")).get("ModTable")
    except (json.JSONDecodeError, AttributeError):
        raise ConfigError(f"{se_config}: must be a JSON object") from None
    if not isinstance(mod_table, str) or not mod_table:
        raise ConfigError(f"{se_config}: 'ModTable' must be a non-empty string")
    coverage = data.get("coverage")
    if not isinstance(coverage, dict):
        raise ConfigError(f"{path}: coverage must be an object")
    test_filter = coverage.get("testFilter", {})
    if not isinstance(test_filter, dict):
        raise ConfigError(f"{path}: 'testFilter' must be an object")
    contexts = [context] if context else data.get("contexts", list(CONTEXTS))
    if (not isinstance(contexts, list) or not contexts or len(set(contexts)) != len(contexts)
            or not all(c in CONTEXTS for c in contexts)):
        raise ConfigError(f"{path}: 'contexts' must be a non-empty list of distinct \"server\" and \"client\"")
    return Config(mod, mod_table, mod / "ScriptExtender" / "Lua", _globs(coverage, "include", ["**/*.lua"], path),
                  _globs(data, "exclude", [], path), test_filter, [c for c in CONTEXTS if c in contexts])


def fnv1a32(data: bytes) -> str:
    """FNV-1a 32 of the raw file bytes after CRLF -> LF (lone CR and any BOM kept); the game Loader computes the same."""
    h = 2166136261
    for b in data.replace(b"\r\n", b"\n"):
        h = ((h ^ b) * 16777619) & 0xFFFFFFFF
    return f"{h:08x}"


def _matches(root: Path, globs: list[str]) -> set[str]:
    """Files matching any glob; a matched directory (Python 3.12 `dir/**`) stands for every file under it."""
    found = set()
    for g in globs:
        for p in root.glob(g):
            found.update([p] if p.is_file() else (f for f in p.rglob("*") if f.is_file()))
    return {p.relative_to(root).as_posix() for p in found}


def build_plan(config: Config, run_id: str) -> tuple[dict, dict[str, str]]:
    """Return the plan and the coverage chunks keyed by `DribbleSpecCoverage/<runId>/<index>.lua`."""
    paths = sorted(_matches(config.lua_root, config.include) - _matches(config.lua_root, config.exclude))
    if not paths:
        raise ConfigError(f"no files match {config.include} minus {config.exclude} under {config.lua_root}")
    files, chunks, next_id = [], {}, 1
    for index, rel in enumerate(paths, start=1):
        source = (config.lua_root / rel).read_bytes()
        try:
            result = instrument(source, first_id=next_id)
        except SourceError as e:
            raise SourceError(f"{rel}: {e}") from None
        next_id += len(result.probes)
        chunks[f"{DATA}/{run_id}/{index}.lua"] = result.chunk
        files.append({"index": index, "path": rel, "sourceHash": fnv1a32(source),
                      "probes": [list(p) for p in result.probes]})
    plan = {"runId": run_id, "modTable": config.modTable, "modDirectory": config.mod.name,
            "testFilter": config.testFilter, "contexts": config.contexts, "files": files}
    return plan, chunks


def line_counts(plan: dict, records: list[dict]) -> dict[int, dict[int, int]]:
    """Per file index, each measured line and the number of records (load or test, any context) that ran it."""
    line_of, counts = {}, {}
    for f in plan["files"]:
        counts[f["index"]] = {}
        for probe, line in f["probes"]:
            line_of[probe] = (f["index"], line)
            counts[f["index"]][line] = 0
    for record in records:
        for file, line in {line_of[p] for p in record["lines"]}:
            counts[file][line] += 1
    return counts


def lcov(plan: dict, counts: dict[int, dict[int, int]], source_files: dict[int, str]) -> str:
    out = [f"TN:{plan['runId']}"]
    for f in plan["files"]:
        lines = counts[f["index"]]
        out.append(f"SF:{source_files[f['index']]}")
        out += [f"DA:{line},{n}" for line, n in sorted(lines.items())]
        out += [f"LF:{len(lines)}", f"LH:{sum(n > 0 for n in lines.values())}", "end_of_record"]
    return "\n".join(out) + "\n"


def summarize(plan: dict, counts: dict[int, dict[int, int]], loaded: set[int]) -> str:
    rows, covered, measured = [], 0, 0
    for f in plan["files"]:
        lines = counts[f["index"]]
        hit = sum(n > 0 for n in lines.values())
        rows.append(_row(f["path"], hit, len(lines)) + ("" if f["index"] in loaded else " (never loaded)"))
        covered, measured = covered + hit, measured + len(lines)
    never = sum(f["index"] not in loaded for f in plan["files"])
    rows.append(_row("Total", covered, measured) + f"; {never} of {len(plan['files'])} files never loaded")
    return "\n".join(rows)


def _row(name: str, covered: int, measured: int) -> str:
    pct = f"{100 * covered / measured:.1f}%" if measured else "n/a"
    return f"{name}: {covered}/{measured} lines ({pct})"


def source_file(path: Path) -> str:
    """`path` relative to the root of its git repository, or absolute outside one."""
    path = path.resolve()
    repo = next((p for p in path.parents if (p / ".git").exists()), None)
    return (path.relative_to(repo) if repo else path).as_posix()


def next_run_id(root: Path) -> str:
    base = run_id = datetime.now().strftime("%Y%m%d-%H%M%S")
    suffix = 1
    while (root / DATA / run_id).exists():
        suffix += 1
        run_id = f"{base}-{suffix}"
    return run_id


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="dribblespec-coverage", description="Line coverage for DribbleSpec mods.")
    sub = parser.add_subparsers(dest="command", required=True)
    p_run = sub.add_parser("run", help="run the tests with line probes; write lcov.info and print the summary")
    p_run.add_argument("--config", required=True, help="path to dribblespec.config.json")
    from .run import cmd_run

    p_run.add_argument("--context", choices=CONTEXTS)
    p_run.set_defaults(func=cmd_run)
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except (ConfigError, SourceError, OSError, json.JSONDecodeError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
