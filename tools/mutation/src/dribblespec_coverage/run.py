"""`run`: set the coverage flag, reset each context, run the tests, collect line hits, and clear the flag."""

import asyncio
import json
import os
import time
from pathlib import Path
from typing import Protocol

from . import DATA, FLAG, build_plan, lcov, line_counts, load_config, next_run_id, source_file, summarize

EVAL_DEADLINE_S = 25.0
MAX_EXPRESSION = 32768  # bg3se_console eval input limit
CALL_OVERHEAD = 200
BATCH_MS = 10000
RESET_WAIT_S = 60.0
RESET_POLL_S = 0.1


class AgentError(Exception):
    pass


class Agent(Protocol):
    """The `Mods.Dribbles.Coverage` calls in one context; each call returns the agent's status string."""

    def generation(self) -> int | None: ...
    def load(self, run_id: str) -> str: ...
    def run(self, run_id: str, test_ids: list[str]) -> str: ...
    def reset(self) -> None:
        """Reset this context and return once DribbleSpec's coverage agent saw ResetCompleted."""


def lua_str(value: str) -> str:
    """Quote `value` as a Lua string literal; control and non-ASCII bytes become decimal escapes."""
    out = []
    for b in value.encode("utf-8"):
        if b in (0x22, 0x5C):
            out.append("\\" + chr(b))
        elif b < 0x20 or b >= 0x7F:
            out.append(f"\\{b:03d}")
        else:
            out.append(chr(b))
    return '"' + "".join(out) + '"'


class ConsoleAgent:
    """Agent calls sent as evals through the shared BG3SE console broker."""

    def __init__(self, loop: asyncio.Runner, session, context: str):
        self._loop, self._session, self._context = loop, session, context

    def generation(self) -> int | None:
        return getattr(self._loop.run(self._session.status()).contexts, self._context).generation

    def _call(self, name: str, args: str) -> str:
        expression = f"Ext.Json.Stringify({{ Mods.Dribbles.Coverage.{name}({args}) }})"
        if len(expression) > MAX_EXPRESSION:
            raise AgentError(f"{name} call is {len(expression)} characters; the console limit is {MAX_EXPRESSION}")
        response = self._loop.run(self._session.eval(self._context, expression, EVAL_DEADLINE_S))
        if response.outcome != "succeeded":
            error = f"{response.error.code}: {response.error.message}" if response.error else response.outcome
            raise AgentError(f"{name} eval {response.outcome}: {error}")
        result = response.result or ""
        # The broker shows a string result as its raw text in double quotes, without escaping.
        if len(result) < 2 or result[0] != '"' or result[-1] != '"':
            raise AgentError(f"unexpected eval result: {result}")
        return json.loads(result[1:-1])[0]

    def load(self, run_id: str) -> str:
        return self._call("Load", lua_str(run_id))

    def run(self, run_id: str, test_ids: list[str]) -> str:
        return self._call("Run", f"{lua_str(run_id)}, {{{', '.join(lua_str(t) for t in test_ids)}}}")

    def reset(self) -> None:
        response = self._loop.run(self._session.reset(self._context, EVAL_DEADLINE_S))
        if response.outcome != "succeeded":
            error = f"{response.error.code}: {response.error.message}" if response.error else response.outcome
            raise AgentError(f"{self._context} reset failed: {error}")
        deadline = time.monotonic() + RESET_WAIT_S
        probe = ("Mods.Dribbles ~= nil and Mods.Dribbles.Coverage ~= nil"
                 " and Mods.Dribbles.Coverage.ResetCompleted == true")
        while True:
            response = self._loop.run(self._session.eval(self._context, probe, 5))
            if response.outcome == "succeeded" and response.result == "true":
                return
            if time.monotonic() >= deadline:
                raise AgentError(f"DribbleSpec was not loaded {RESET_WAIT_S:.0f} s after a {self._context} reset")
            time.sleep(RESET_POLL_S)


def se_user_root() -> Path:
    return Path(os.environ["LOCALAPPDATA"]) / "Larian Studios" / "Baldur's Gate 3" / "Script Extender"


def read_jsonl(path: Path) -> list[dict]:
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _check(call: str, status: str) -> None:
    if status != "ok":
        raise AgentError(f"{call}: {status}")


def clear_stale_flag(root: Path, agents: dict[str, Agent]) -> None:
    """A flag left by a stopped run keeps the contexts instrumented: delete it and reset them."""
    flag = root / FLAG
    if flag.exists():
        flag.unlink()
        for agent in agents.values():
            agent.reset()


def _run_tests(agent: Agent, run_id: str, tests: list[str], path: Path) -> None:
    """Send the tests in batches: one first, then as many as fit the mean duration and the console limit."""
    start, size = 0, 1
    while start < len(tests):
        batch, length = [], CALL_OVERHEAD
        for test in tests[start : start + size]:
            if batch and length + len(lua_str(test)) + 2 > MAX_EXPRESSION:
                break
            batch.append(test)
            length += len(lua_str(test)) + 2
        generation = agent.generation()
        _check("Run", agent.run(run_id, batch))
        if agent.generation() != generation:
            raise AgentError("the Lua context restarted during a test batch")
        start += len(batch)
        durations = [r["durationMs"] for r in read_jsonl(path) if r["test"] != "load"]
        size = max(1, int(BATCH_MS // max(sum(durations) / len(durations), 1)))


def run_coverage(plan: dict, chunks: dict[str, str], root: Path, agents: dict[str, Agent]) -> dict[str, list[dict]]:
    """Write the run, set the flag, then per context reset, Load and run every test; clear the flag and reset after."""
    clear_stale_flag(root, agents)
    run_id = plan["runId"]
    run_dir = root / DATA / run_id
    run_dir.mkdir(parents=True)
    for chunk_path, chunk in chunks.items():
        (root / chunk_path).write_text(chunk, encoding="utf-8", newline="")
    (run_dir / "plan.json").write_text(json.dumps(plan), encoding="utf-8")
    (root / FLAG).write_text(json.dumps({"runId": run_id}), encoding="utf-8")
    records = {}
    try:
        for context in plan["contexts"]:
            agent = agents[context]
            (run_dir / context).mkdir()
            try:
                agent.reset()
                _check("Load", agent.load(run_id))
                tests = json.loads((run_dir / context / "tests.json").read_text(encoding="utf-8"))
                _run_tests(agent, run_id, tests, run_dir / context / "coverage.jsonl")
            except AgentError as e:
                raise AgentError(f"{context}: {e}") from e
            records[context] = read_jsonl(run_dir / context / "coverage.jsonl")
    finally:
        (root / FLAG).unlink(missing_ok=True)
        for context in plan["contexts"]:
            agents[context].reset()
    return records


def cmd_run(args) -> int:
    config = load_config(Path(args.config), args.context)
    root = se_user_root()
    plan, chunks = build_plan(config, next_run_id(root))
    try:
        from bg3se_console.core import AgentRuntime
        from bg3se_console.mcp import SharedRuntimeSession
    except ImportError:
        print("error: bg3se_console is not installed; see tools/mutation/README.md")
        return 1
    loop = asyncio.Runner()
    session = SharedRuntimeSession(AgentRuntime)
    try:
        loop.run(session.start())
        try:
            records = run_coverage(plan, chunks, root, {c: ConsoleAgent(loop, session, c) for c in plan["contexts"]})
        finally:
            loop.run(session.close())
    except AgentError as e:
        print(f"error: {e}")
        return 1
    finally:
        loop.close()
    all_records = [r for rs in records.values() for r in rs]
    loaded = {i for r in all_records if r["test"] == "load" for i in r["files"]}
    counts = line_counts(plan, all_records)
    source_files = {f["index"]: source_file(config.lua_root / f["path"]) for f in plan["files"]}
    run_dir = root / DATA / plan["runId"]
    (run_dir / "lcov.info").write_text(lcov(plan, counts, source_files), encoding="utf-8", newline="\n")
    failed = [r["test"] for r in all_records if r["test"] != "load" and r["status"] != "passed"]
    print(summarize(plan, counts, loaded))
    print(f"Tests: {sum(r['test'] != 'load' for r in all_records)} runs, {len(failed)} not passed")
    print(f"lcov: {run_dir / 'lcov.info'}")
    return 0
