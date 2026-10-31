"""`coverage`: run each test once with line probes, then write `lcov.info` and print line coverage per file."""

import json
from pathlib import Path

from . import build_plan, load_config, next_run_id
from .run import Agent, AgentError, Console, ConsoleAgent, GameUnresponsive, _check, _dry_run, _Run, se_user_root, write_run


def run_coverage(plan: dict, run_dir: Path, agents: dict[str, Agent]) -> dict[str, list[dict]]:
    """Per plan context: Prepare, dry run every selected test, Restore; return the passed tests' coverage lines."""
    by_context = {}
    for context in plan["contexts"]:
        run = _Run(plan, run_dir / context, agents[context])
        run.dir.mkdir()
        try:
            _check("Prepare", run.agent.prepare(run.id))
            run.generation = run.agent.generation()
            tests = json.loads((run.dir / "tests.json").read_text(encoding="utf-8"))
            if not tests:
                raise AgentError(f"no tests match the test filter {json.dumps(plan['testFilter'])}")
            by_context[context] = _dry_run(run, tests)
        except GameUnresponsive as e:
            raise type(e)(f"{context}: {e}") from e
        except AgentError as e:
            status = run.agent.restore(run.id)
            raise AgentError(f"{context}: {e}" + ("" if status == "ok" else f"; Restore: {status}")) from e
        _check("Restore", run.agent.restore(run.id))
    return by_context


def line_counts(plan: dict, by_context: dict[str, list[dict]]) -> dict[int, dict[int, int]]:
    """Per file index, each measured line and the number of passed (context, test) runs that hit a probe on it."""
    line_of = {}
    counts: dict[int, dict[int, int]] = {}
    for f in plan["files"]:
        counts[f["index"]] = {}
        for probe, line in f["probes"]:
            line_of[probe] = (f["index"], line)
            counts[f["index"]][line] = 0
    for coverage in by_context.values():
        for c in coverage:
            for file, line in {line_of[p] for p in c["lines"]}:
                counts[file][line] += 1
    return counts


def lcov(plan: dict, counts: dict[int, dict[int, int]], source_files: dict[int, str]) -> str:
    """LCOV tracefile text: one record per file with `DA` per measured line (count = runs that hit it)."""
    out = [f"TN:{plan['runId']}"]
    for f in plan["files"]:
        lines = counts[f["index"]]
        out.append(f"SF:{source_files[f['index']]}")
        out += [f"DA:{line},{n}" for line, n in sorted(lines.items())]
        out += [f"LF:{len(lines)}", f"LH:{sum(n > 0 for n in lines.values())}", "end_of_record"]
    return "\n".join(out) + "\n"


def summarize(plan: dict, counts: dict[int, dict[int, int]]) -> str:
    rows, covered, measured, unmeasured = [], 0, 0, 0
    for f in plan["files"]:
        lines = counts[f["index"]]
        hit = sum(n > 0 for n in lines.values())
        rows.append(_row(f["path"], hit, len(lines), len(f["unmeasured"])))
        covered, measured, unmeasured = covered + hit, measured + len(lines), unmeasured + len(f["unmeasured"])
    rows.append(_row("Total", covered, measured, unmeasured))
    return "\n".join(rows)


def _row(name: str, covered: int, measured: int, unmeasured: int) -> str:
    pct = f"{100 * covered / measured:.1f}%" if measured else "n/a"
    return f"{name}: {covered}/{measured} lines covered ({pct}), {unmeasured} not measured"


def source_file(path: Path) -> str:
    """`path` relative to the root of its git repository, or absolute outside one."""
    path = path.resolve()
    repo = next((p for p in path.parents if (p / ".git").exists()), None)
    return (path.relative_to(repo) if repo else path).as_posix()


def cmd_coverage(args) -> int:
    config = load_config(Path(args.config))
    root = se_user_root()
    plan, chunks = build_plan(config, next_run_id(root), probes=True)
    source_files = {f["index"]: source_file(config.lua_root / f["path"]) for f in plan["files"]}
    run_dir = write_run(plan, chunks, root)
    try:
        console = Console()
        try:
            by_context = run_coverage(plan, run_dir, {c: ConsoleAgent(console, c) for c in plan["contexts"]})
        finally:
            console.close()
    except AgentError as e:
        print(f"error: {e}")
        return 1
    counts = line_counts(plan, by_context)
    (run_dir / "lcov.info").write_text(lcov(plan, counts, source_files), encoding="utf-8", newline="\n")
    print(summarize(plan, counts))
    print(f"lcov: {run_dir / 'lcov.info'}")
    return 0
