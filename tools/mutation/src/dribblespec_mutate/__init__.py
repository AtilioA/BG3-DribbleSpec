"""dribblespec-mutate: mutation testing host for DribbleSpec."""

import argparse
import json
import sys
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from .instrument import SourceError, instrument


class ConfigError(Exception):
    pass


CUT_KEYS = ("modTable", "modDirectory", "ownerModuleUUID", "luaRoot")
CONTEXTS = ("server", "client")  # also the run order


@dataclass
class Config:
    dir: Path
    modTable: str
    lua_root: Path
    files: list[str]
    testFilter: dict
    ignoreCalls: list[str]
    contexts: list[str]
    exclude: list[str]


def load_config(path: Path, group: str = "default", context: str | None = None) -> Config:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ConfigError(f"{path}: config must be an object")
    for key in (*CUT_KEYS, "files", "testFilter", "ignoreCalls", "include"):
        if key in data:
            raise ConfigError(f"{path}: '{key}' is no longer supported; set 'mod' to the Mods/<Folder> directory "
                              "(relative to the config) and remove 'modTable', 'modDirectory', 'ownerModuleUUID', 'luaRoot'")
    if not isinstance(data.get("mod"), str) or not data["mod"]:
        raise ConfigError(f"{path}: 'mod' must be a non-empty path to the Mods/<Folder> directory")
    mod = (path.parent / data["mod"]).resolve()
    se_config = mod / "ScriptExtender" / "Config.json"
    if not se_config.is_file():
        raise ConfigError(f"{path}: {se_config} not found; 'mod' must point at the Mods/<Folder> directory")
    try:
        se_data = json.loads(se_config.read_text(encoding="utf-8-sig"))
    except json.JSONDecodeError as e:
        raise ConfigError(f"{se_config}: not valid JSON: {e}") from None
    if not isinstance(se_data, dict):
        raise ConfigError(f"{se_config}: must be a JSON object")
    mod_table = se_data.get("ModTable")
    if not isinstance(mod_table, str) or not mod_table:
        raise ConfigError(f"{se_config}: 'ModTable' must be a non-empty string")
    mutation = data.get("mutation")
    if not isinstance(mutation, dict) or not isinstance(mutation.get("groups"), dict):
        raise ConfigError(f"{path}: mutation.groups must be an object")
    selection = mutation["groups"].get(group)
    if not isinstance(selection, dict):
        raise ConfigError(f"{path}: unknown mutation group {group!r}")
    files = selection.get("files")
    if not isinstance(files, list) or not files or not all(isinstance(f, str) for f in files):
        raise ConfigError(f"{path}: 'files' must be a non-empty list of globs")
    test_filter = selection.get("testFilter", {})
    if not isinstance(test_filter, dict):
        raise ConfigError(f"{path}: 'testFilter' must be an object")
    ignore_calls = mutation.get("ignoreCalls", [])
    if not isinstance(ignore_calls, list) or not all(isinstance(c, str) for c in ignore_calls):
        raise ConfigError(f"{path}: 'ignoreCalls' must be a list of strings")
    contexts = [context] if context else data.get("contexts", ["server", "client"])
    if (not isinstance(contexts, list) or not contexts or len(set(contexts)) != len(contexts)
            or not all(c in CONTEXTS for c in contexts)):
        raise ConfigError(f"{path}: 'contexts' must be a non-empty list of distinct \"server\" and \"client\"")
    exclude = data.get("exclude", [])
    if not isinstance(exclude, list) or not all(isinstance(g, str) and g for g in exclude):
        raise ConfigError(f"{path}: exclude must be a list of globs")
    return Config(path.parent, mod_table, mod / "ScriptExtender" / "Lua", files, test_filter, ignore_calls,
                  [c for c in CONTEXTS if c in contexts], exclude)


def fnv1a32(data: bytes) -> str:
    """FNV-1a 32 of the raw file bytes after CRLF -> LF (lone CR and any BOM kept)."""
    h = 2166136261
    for b in data.replace(b"\r\n", b"\n"):
        h = ((h ^ b) * 16777619) & 0xFFFFFFFF
    return f"{h:08x}"


def build_plan(config: Config, run_id: str) -> tuple[dict, dict[str, str]]:
    """Return the plan and the patch chunks keyed by `DribbleSpecMutation/<runId>/<index>.lua`."""
    lua_root = config.lua_root
    from dribblespec_coverage import _matches
    paths = sorted({p.relative_to(lua_root).as_posix() for g in config.files for p in lua_root.glob(g) if p.is_file()} - _matches(lua_root, config.exclude))
    if not paths:
        raise ConfigError(f"no files match {config.files} under {lua_root}")
    files, mutants, chunks = [], [], {}
    for index, rel in enumerate(paths, start=1):
        source = (lua_root / rel).read_bytes()
        try:
            result = instrument(source, first_id=len(mutants) + 1, ignore_calls=config.ignoreCalls)
        except SourceError as e:
            raise SourceError(f"{rel}: {e}") from None
        chunks[f"DribbleSpecMutation/{run_id}/{index}.lua"] = result.chunk
        files.append({"index": index, "path": rel, "sourceHash": fnv1a32(source), "targets": result.targets})
        for m in result.mutants:
            record = {"file": index, "id": m.id, "operator": m.operator, "original": m.original,
                      "replacement": m.replacement, "line": m.line}
            if m.ignoredReason is not None:
                record["ignoredReason"] = m.ignoredReason
            mutants.append(record)
    plan = {"runId": run_id, "modTable": config.modTable, "testFilter": config.testFilter,
            "contexts": config.contexts, "files": files, "mutants": mutants}
    return plan, chunks


def format_mutant(plan: dict, m: dict) -> str:
    line = f"{plan['files'][m['file'] - 1]['path']}:{m['line']} {m['operator']} {m['original']} -> {m['replacement']}"
    return line + (f"  [Ignored: {m['ignoredReason']}]" if "ignoredReason" in m else "")


def ignored_per_file(plan: dict) -> list[str]:
    """One `path: n of m ignored` line per file that has mutants."""
    lines = []
    for f in plan["files"]:
        own = [m for m in plan["mutants"] if m["file"] == f["index"]]
        if own:
            lines.append(f"{f['path']}: {sum('ignoredReason' in m for m in own)} of {len(own)} ignored")
    return lines


def next_run_id(root: Path) -> str:
    """A `YYYYMMDD-HHMMSS` run id, suffixed `-2`, `-3`, ... while that run directory exists under `root`."""
    base = run_id = datetime.now().strftime("%Y%m%d-%H%M%S")
    suffix = 1
    while (root / "DribbleSpecMutation" / run_id).exists():
        suffix += 1
        run_id = f"{base}-{suffix}"
    return run_id


def cmd_list(args) -> int:
    config = load_config(Path(args.config), args.group, args.context)
    out = Path(args.out) if args.out else config.dir / ".dribblespec-mutation"
    run_id = next_run_id(out)
    plan, chunks = build_plan(config, run_id)
    (out / "DribbleSpecMutation" / run_id).mkdir(parents=True)
    for patch_path, chunk in chunks.items():
        (out / patch_path).write_text(chunk, encoding="utf-8", newline="")
    plan_file = out / "DribbleSpecMutation" / run_id / "plan.json"
    plan_file.write_text(json.dumps(plan, indent=2), encoding="utf-8")
    for m in plan["mutants"]:
        print(format_mutant(plan, m))
    for line in ignored_per_file(plan):
        print(line)
    ignored = sum("ignoredReason" in m for m in plan["mutants"])
    print(f"{len(plan['mutants'])} mutants ({ignored} ignored) in {len(plan['files'])} files; plan: {plan_file}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="dribblespec-mutate", description="Mutation testing for DribbleSpec mods.")
    sub = parser.add_subparsers(dest="command", required=True)
    p_list = sub.add_parser("list", help="list mutants and write the plan and patch chunks")
    p_list.add_argument("--config", required=True, help="path to the mutation config JSON")
    p_list.add_argument("--out", help="work directory (default: .dribblespec-mutation/ next to the config)")
    p_list.add_argument("--group", default="default")
    p_list.add_argument("--context", choices=CONTEXTS)
    p_list.set_defaults(func=cmd_list)
    from .run import cmd_resume, cmd_run
    from .tests import cmd_tests
    p_tests = sub.add_parser("tests", help="run a mutation group selection without instrumentation")
    p_tests.add_argument("--config", required=True)
    p_tests.add_argument("--group", default="default")
    p_tests.add_argument("--context", choices=CONTEXTS)
    p_tests.set_defaults(func=cmd_tests)

    p_run = sub.add_parser("run", help="run the mutants in the game and print the summary")
    p_run.add_argument("--config", required=True, help="path to the mutation config JSON")
    p_run.add_argument("--group", default="default")
    p_run.add_argument("--context", choices=CONTEXTS)
    p_run.set_defaults(func=cmd_run)
    p_resume = sub.add_parser("resume", help="continue a stopped run and print the summary")
    p_resume.add_argument("run_id", help="the run id that the stopped run printed")
    p_resume.set_defaults(func=cmd_resume)
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except (ConfigError, SourceError, OSError, json.JSONDecodeError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
