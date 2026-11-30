"""`run`: drive the in-game agent over a plan and summarize the mutant statuses."""

import asyncio
import json
import os
import time
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Protocol

from . import build_plan, format_mutant, ignored_per_file, load_config, next_run_id

STATUSES = ("Killed", "Survived", "NoCoverage", "Timeout", "RuntimeError", "Ignored")
EVAL_DEADLINE_S = 25.0
MAX_EXPRESSION = 32768  # bg3se_console eval input limit


LATE_LINE_WAIT_S = 60.0  # from the call's send time: the 25 s eval deadline, the agent's 20 s wall clock, margin
LATE_LINE_POLL_S = 1.0
DRY_RUN_BATCH_MS = 10000
CALL_OVERHEAD = 200  # characters of an eval around its test id list
RESET_WAIT_S = 60.0  # after a reset, until the mutation agent is loaded again
RESET_POLL_S = 0.1
COVERAGE_FLAG = "DribbleSpecCoverage/active.json"  # written by dribblespec-coverage while its run is active


class AgentError(Exception):
    pass


class EvalOutcomeUnknown(AgentError):
    """The eval may have run in game, but its result never came back (for example, a missed deadline)."""


class GameUnresponsive(AgentError):
    """No line arrived within the wait bound; the game may be hung, so no further call is sent."""


class Agent(Protocol):
    """The `Mods.Dribbles.Mutation` calls; each returns the agent's status string."""

    def generation(self) -> int | None: ...
    def prepare(self, run_id: str) -> str: ...
    def dry_run(self, run_id: str, test_ids: list[str]) -> str: ...
    def checkpoint(self, run_id: str, sets: list[tuple[int, tuple[str, ...]]]) -> str: ...
    def run_mutant(self, run_id: str, mutant_id: int, test_ids: list[str], attempt: int) -> str: ...
    def restore(self, run_id: str) -> str: ...
    def reset(self) -> None:
        """Reset this agent's Lua context and return once it is available at a new generation."""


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


def lua_list(values: list[str]) -> str:
    return "{" + ", ".join(lua_str(v) for v in values) + "}"


def lua_set(index: int, tests: tuple[str, ...]) -> str:
    return f"{{ set = {index}, tests = {lua_list(list(tests))} }}"


def decode_result(result: str) -> str:
    """Decode an eval of `Ext.Json.Stringify({ status })`.

    The broker shows a string result as its raw text in double quotes, without escaping.
    """
    if len(result) < 2 or result[0] != '"' or result[-1] != '"':
        raise AgentError(f"unexpected eval result: {result}")
    return json.loads(result[1:-1])[0]


class Console:
    """One session with the shared BG3SE console broker."""

    def __init__(self):
        try:
            from bg3se_console.broker import BrokerDisconnected
            from bg3se_console.core import AgentRuntime
            from bg3se_console.mcp import SharedRuntimeSession
        except ImportError:
            raise AgentError("bg3se_console is not installed; run `uv pip install -e "
                             "C:/Users/AAD/Git/llm-skills/.agents/skills/bg3se-console-ops/bg3se-console-mcp`") from None
        self.broker_disconnected = BrokerDisconnected
        self.loop = asyncio.Runner()
        self.session = SharedRuntimeSession(AgentRuntime)
        self.loop.run(self.session.start())

    def close(self) -> None:
        try:
            self.loop.run(self.session.close())
        finally:
            self.loop.close()


class ConsoleAgent:
    """Agent calls sent as evals in one Lua context through a `Console`."""

    def __init__(self, console: Console, context: str):
        self._console, self._context = console, context

    def _run(self, name: str, coro):
        try:
            return self._console.loop.run(coro)
        except self._console.broker_disconnected as e:
            raise AgentError(f"{name}: broker disconnected: {e}") from None

    def generation(self) -> int | None:
        return getattr(self._run("status", self._console.session.status()).contexts, self._context).generation

    def _call(self, name: str, args: str) -> str:
        expression = f"Ext.Json.Stringify({{ Mods.Dribbles.Mutation.{name}({args}) }})"
        if len(expression) > MAX_EXPRESSION:
            raise AgentError(f"{name} call is {len(expression)} characters; the console limit is {MAX_EXPRESSION}")
        response = self._run(name, self._console.session.eval(self._context, expression, EVAL_DEADLINE_S))
        if response.outcome != "succeeded":
            error = f"{response.error.code}: {response.error.message}" if response.error else response.outcome
            if response.outcome == "unknown":
                raise EvalOutcomeUnknown(f"{name} eval outcome unknown: {error}")
            raise AgentError(f"{name} eval failed: {error}")
        return decode_result(response.result or "")

    def prepare(self, run_id: str) -> str:
        return self._call("Prepare", lua_str(run_id))

    def dry_run(self, run_id: str, test_ids: list[str]) -> str:
        return self._call("DryRun", f"{lua_str(run_id)}, {lua_list(test_ids)}")

    def checkpoint(self, run_id: str, sets: list[tuple[int, tuple[str, ...]]]) -> str:
        return self._call("Checkpoint", f"{lua_str(run_id)}, {{{', '.join(lua_set(i, t) for i, t in sets)}}}")

    def run_mutant(self, run_id: str, mutant_id: int, test_ids: list[str], attempt: int) -> str:
        return self._call("RunMutant", f"{lua_str(run_id)}, {mutant_id}, {lua_list(test_ids)}, {attempt}")

    def restore(self, run_id: str) -> str:
        return self._call("Restore", lua_str(run_id))

    def reset(self) -> None:
        session, context = self._console.session, self._context
        response = self._run("reset", session.reset(context, EVAL_DEADLINE_S))
        reset = next((c for c in response.contexts if c.context == context), None)
        if response.outcome != "succeeded" or reset is None or reset.new_generation is None:
            error = f"{response.error.code}: {response.error.message}" if response.error else response.outcome
            raise AgentError(f"{context} reset failed: {error}")
        deadline = time.monotonic() + RESET_WAIT_S
        # Waits for BG3SE's ResetCompleted (after all mods load); the debugger reports `loaded` earlier.
        while True:
            probe = self._run("eval", session.eval(
                context, "Mods.Dribbles ~= nil and Mods.Dribbles.Mutation ~= nil and Mods.Dribbles.Mutation.ResetCompleted == true", 5))
            if probe.outcome == "succeeded" and probe.result == "true":
                return
            if time.monotonic() >= deadline:
                raise AgentError(f"the mutation agent was not loaded {RESET_WAIT_S:.0f} s after a {context} reset")
            time.sleep(RESET_POLL_S)


def se_user_root() -> Path:
    return Path(os.environ["LOCALAPPDATA"]) / "Larian Studios" / "Baldur's Gate 3" / "Script Extender"


def read_jsonl(path: Path, offset: int = 0) -> list[dict]:
    """Parse one JSON object per line from byte `offset`; a truncated last line is ignored."""
    if not path.exists():
        return []
    with open(path, "rb") as f:
        f.seek(offset)
        text = f.read().decode("utf-8")
    lines = [line for line in text.splitlines() if line.strip()]
    records = []
    for i, line in enumerate(lines):
        try:
            records.append(json.loads(line))
        except json.JSONDecodeError:
            if i != len(lines) - 1:
                raise AgentError(f"{path}: line {i + 1} is not valid JSON") from None
    return records


def _check(call: str, status: str) -> None:
    if status != "ok":
        raise AgentError(f"{call}: {status}")


def _host_result(mutant_id: int, status: str, message: str | None = None) -> dict:
    result = {"mutantId": mutant_id, "status": status}
    if message is not None:
        result["message"] = message
    return result | {"killedBy": [], "passed": 0, "failed": 0, "skipped": 0, "durationMs": 0, "attempt": 1}


def _resume_hint(run_id: str) -> str:
    return f"run {run_id} stopped; resume it with `dribblespec-mutate resume {run_id}`"


class GenerationChanged(Exception):
    """The run's Lua context generation changed while a line was pending."""


@dataclass
class _Run:
    plan: dict
    dir: Path
    agent: Agent
    generation: int | None = None

    @property
    def id(self) -> str:
        return self.plan["runId"]

    def arm(self) -> None:
        """Restore, then Prepare: after a reattach Restore removes the kept patches; after a reset it is a no-op."""
        _check("Restore", self.agent.restore(self.id))
        _check("Prepare", self.agent.prepare(self.id))
        self.generation = self.agent.generation()

    def generation_changed(self) -> bool:
        current = self.agent.generation()
        return current is not None and current != self.generation

    def before_call(self) -> None:
        if self.generation_changed():
            self.arm()

    def recover(self) -> None:
        self.agent.reset()
        self.arm()


def _size(path: Path) -> int:
    return path.stat().st_size if path.exists() else 0


def _wait_for_line(run: _Run, path: Path, offset: int, found: Callable[[dict], bool], sent: float) -> bool:
    """After an unknown eval outcome, poll `path` past `offset` until a line matches; False past the bound."""
    while True:
        if run.generation_changed():
            raise GenerationChanged
        if any(found(r) for r in read_jsonl(path, offset)):
            return True
        if time.monotonic() - sent >= LATE_LINE_WAIT_S:
            return False
        time.sleep(LATE_LINE_POLL_S)


def _append_lines(path: Path, lines: list[dict]) -> None:
    # Drop a partial agent line so the host lines start on a line of their own.
    path.touch()
    with open(path, "r+b") as f:
        data = f.read()
        if not data.endswith(b"\n"):
            f.seek(data.rfind(b"\n") + 1)
            f.truncate()
        f.write("".join(json.dumps(line) + "\n" for line in lines).encode("utf-8"))


def _append_timeout(path: Path, mutant_id: int, attempt: int) -> None:
    _append_lines(path, [_host_result(mutant_id, "Timeout", "no result line after the eval deadline") | {"attempt": attempt}])


def _send_batched(run: _Run, name: str, items: list, item_text: Callable[[object], str],
                  send: Callable[[list], str], path: Path, is_last: Callable[[dict, object], bool]) -> None:
    """Send `items` in batches: one first, then as many as fit the measured mean duration and the console limit.

    A batch pending across a generation change is sent again once, after re-arming.
    """
    start = 0
    size = 1
    resent = False
    while start < len(items):
        batch = [items[start]]
        length = CALL_OVERHEAD + len(item_text(items[start]))
        while len(batch) < size and start + len(batch) < len(items):
            item = len(item_text(items[start + len(batch)])) + 2  # ", " separator
            if length + item > MAX_EXPRESSION:
                break
            length += item
            batch.append(items[start + len(batch)])
        run.before_call()
        offset, sent = _size(path), time.monotonic()
        try:
            _check(name, send(batch))
        except EvalOutcomeUnknown:
            last = batch[-1]
            try:
                if not _wait_for_line(run, path, offset, lambda r: is_last(r, last), sent):
                    raise GameUnresponsive(f"{name}: no line after the eval deadline (game hung or batch failed); {_resume_hint(run.id)}")
            except GenerationChanged:
                if resent:
                    raise GameUnresponsive(f"{name}: the context generation changed again while a line was pending; {_resume_hint(run.id)}") from None
                run.arm()
                resent = True
                continue
        start += len(batch)
        resent = False
        durations = [r["durationMs"] for r in read_jsonl(path)]
        if durations:
            size = max(1, int(DRY_RUN_BATCH_MS // max(sum(durations) / len(durations), 1)))


def _dry_run(run: _Run, test_ids: list[str]) -> list[dict]:
    """Dry run every test, print the skipped count per reason, and return the passed tests' coverage."""
    path = run.dir / "coverage.jsonl"
    _send_batched(run, "DryRun", test_ids, lua_str, lambda batch: run.agent.dry_run(run.id, batch), path,
                  lambda c, last: c["test"] == last)
    # A batch sent again after a generation change repeats its lines; the last line per test wins.
    coverage = list({c["test"]: c for c in read_jsonl(path)}.values())
    skipped = Counter(c["skipReason"] for c in coverage if c["status"] == "skipped")
    if skipped:
        print(f"Skipped at baseline: {skipped.total()}")
        for reason, count in skipped.most_common():
            print(f"  {count} {reason.encode('ascii', 'backslashreplace').decode()}")
    passed = [c for c in coverage if c["status"] == "passed"]
    if not passed:
        raise AgentError("DryRun: no test left after dropping skipped tests")
    return passed


def _check_sets(run: _Run, sets: list[tuple[str, ...]]) -> dict[tuple[str, ...], bool]:
    """Run each set with no mutant; return whether it passed. Set indexes continue after those in checkpoint.jsonl."""
    path = run.dir / "checkpoint.jsonl"
    first = max((r["set"] for r in read_jsonl(path)), default=0) + 1
    indexed = list(enumerate(sets, start=first))
    _send_batched(run, "Checkpoint", indexed, lambda s: lua_set(*s), lambda batch: run.agent.checkpoint(run.id, batch),
                  path, lambda r, last: r["set"] == last[0])
    status = {r["set"]: r["status"] for r in read_jsonl(path)}
    return {tests: status.get(index) == "passed" for index, tests in indexed}


def _checkpoint(run: _Run, covering: dict[int, list[str]]) -> set[str]:
    """Run each distinct covering set with no mutant; exclude every test of a failing set until all sets pass."""
    excluded: set[str] = set()
    passed: set[tuple[str, ...]] = set()
    while True:
        pending = list(dict.fromkeys(tuple(t for t in tests if t not in excluded) for tests in covering.values()))
        pending = [s for s in pending if s and s not in passed]
        if not pending:
            break
        for tests, ok in _check_sets(run, pending).items():
            if ok:
                passed.add(tests)
            else:
                excluded.update(tests)
    if covering and all(set(tests) <= excluded for tests in covering.values()):
        raise AgentError("every covering test failed the baseline checkpoint")
    (run.dir / "excluded.json").write_text(json.dumps(sorted(excluded)), encoding="utf-8")
    return excluded


def _run_mutant(run: _Run, mutant_id: int, tests: list[str], attempt: int) -> tuple[str, int]:
    """Run one mutant and return its status and attempt; a generation change while its line is pending re-runs it once as attempt 2."""
    path = run.dir / "results.jsonl"
    while True:
        run.before_call()
        current = run.dir / "current.json"
        current.with_suffix(".tmp").write_text(json.dumps({"mutantId": mutant_id, "attempt": attempt}), encoding="utf-8")
        os.replace(current.with_suffix(".tmp"), current)
        offset, sent = _size(path), time.monotonic()
        try:
            _check(f"RunMutant {mutant_id}", run.agent.run_mutant(run.id, mutant_id, tests, attempt))
        except EvalOutcomeUnknown:
            try:
                found = _wait_for_line(run, path, offset, lambda r: r.get("mutantId") == mutant_id, sent)
            except GenerationChanged:
                if attempt == 2:
                    raise GameUnresponsive(f"RunMutant {mutant_id}: the context generation changed again while a line was pending; {_resume_hint(run.id)}") from None
                run.arm()
                attempt = 2
                continue
            if not found:
                _append_timeout(path, mutant_id, attempt)
                raise GameUnresponsive(
                    f"RunMutant {mutant_id}: no line after the eval deadline (game hung or batch failed); {_resume_hint(run.id)}") from None
        lines = [r for r in read_jsonl(path, offset) if r.get("mutantId") == mutant_id]
        if not lines:
            raise AgentError(f"RunMutant {mutant_id}: no result line")
        return lines[-1]["status"], attempt


def _run_mutants(run: _Run, covering: dict[int, list[str]], results: dict[int, dict], current: int | None) -> None:
    """Run each covered mutant without a result; after each file, checkpoint its covering sets and recover on failure.

    On resume, only the file of the `current` mutant can be unfinished; its recovery state is rebuilt from `results`.
    """
    by_file: dict[int, list[int]] = {}
    current_file = None
    for m in run.plan["mutants"]:
        if covering.get(m["id"]):
            by_file.setdefault(m["file"], []).append(m["id"])
        if m["id"] == current:
            current_file = m["file"]
    for file, ids in by_file.items():
        if file != current_file and all(i in results for i in ids):
            continue
        killed = [i for i in ids if i in results and (results[i]["status"], results[i]["attempt"]) == ("Killed", 1)]
        for mutant_id in ids:
            tests = covering[mutant_id]
            done = results.get(mutant_id)
            if done is None:
                status, attempt = _run_mutant(run, mutant_id, tests, 1)
            elif mutant_id == current and (done["status"], done["attempt"]) == ("RuntimeError", 1):
                status, attempt = "RuntimeError", 1
            else:
                continue
            if status == "RuntimeError" and attempt == 1 and not _check_sets(run, [tuple(tests)])[tuple(tests)]:
                run.recover()
                _run_mutant(run, mutant_id, tests, 2)
                for killed_id in killed:
                    _run_mutant(run, killed_id, covering[killed_id], 2)
                killed = []
            elif status == "Killed" and attempt == 1:
                killed.append(mutant_id)
        sets = list(dict.fromkeys(tuple(covering[i]) for i in ids))
        if not all(_check_sets(run, sets).values()):
            run.recover()
            for mutant_id in killed:
                _run_mutant(run, mutant_id, covering[mutant_id], 2)


def _covering(plan: dict, coverage: list[dict]) -> dict[int, list[str]]:
    return {m["id"]: [c["test"] for c in coverage if m["id"] in (c["hits"] or [])] for m in plan["mutants"]
            if "ignoredReason" not in m}


def _baseline(run: _Run, test_ids: list[str], skip: set[int]) -> tuple[list[dict], set[str]]:
    """Dry run and checkpoint, or read both from a stopped run that finished them; return passed coverage and excluded tests."""
    excluded_path = run.dir / "excluded.json"
    if excluded_path.exists():
        coverage = {c["test"]: c for c in read_jsonl(run.dir / "coverage.jsonl")}.values()
        return [c for c in coverage if c["status"] == "passed"], set(json.loads(excluded_path.read_text(encoding="utf-8")))
    # A stop inside the baseline changed no mutant result, so the baseline runs again from the start.
    for name in ("coverage.jsonl", "checkpoint.jsonl"):
        (run.dir / name).unlink(missing_ok=True)
    coverage = _dry_run(run, test_ids)
    return coverage, _checkpoint(run, {i: t for i, t in _covering(run.plan, coverage).items() if t and i not in skip})


def _run_agent(run: _Run, skip: set[int]) -> None:
    """Run the baseline, append the host-classified results, then run each covered mutant without a result.

    Mutants in `skip` (killed in an earlier context) get no line in this context.
    """
    plan = run.plan
    test_ids = json.loads((run.dir / "tests.json").read_text(encoding="utf-8"))
    if not test_ids:
        raise AgentError(f"no tests match the test filter {json.dumps(plan['testFilter'])}")
    coverage, excluded = _baseline(run, test_ids, skip)
    covering = {i: t for i, t in _covering(plan, coverage).items() if i not in skip}
    results_path = run.dir / "results.jsonl"
    lines = read_jsonl(results_path)
    host = []
    current_path = run.dir / "current.json"
    current = None
    if current_path.exists():
        current = json.loads(current_path.read_text(encoding="utf-8"))
        if not any(r["mutantId"] == current["mutantId"] and r["attempt"] >= current["attempt"] for r in lines):
            host.append(_host_result(current["mutantId"], "Timeout", "running when the run stopped")
                        | {"attempt": current["attempt"], "resume": True})
    done = {r["mutantId"] for r in lines + host}
    for m in plan["mutants"]:
        if m["id"] in done or m["id"] in skip:
            continue
        if "ignoredReason" in m:
            host.append(_host_result(m["id"], "Ignored", m["ignoredReason"]))
        elif not covering[m["id"]]:
            host.append(_host_result(m["id"], "NoCoverage"))
        elif all(t in excluded for t in covering[m["id"]]):
            host.append(_host_result(m["id"], "Ignored", "order-dependent tests"))
    _append_lines(results_path, host)
    _run_mutants(run, {i: [t for t in tests if t not in excluded] for i, tests in covering.items()},
                 {r["mutantId"]: r for r in lines + host}, current and current["mutantId"])


def run_plan(plan: dict, chunks: dict[str, str], root: Path, agents: dict[str, Agent]) -> dict[int, dict]:
    """Write the plan under `root`, drive the agent of each plan context, and return the result per mutant id."""
    run_dir = root / "DribbleSpecMutation" / plan["runId"]
    run_dir.mkdir(parents=True)
    for patch_path, chunk in chunks.items():
        (root / patch_path).write_text(chunk, encoding="utf-8", newline="")
    (run_dir / "plan.json").write_text(json.dumps(plan, indent=2), encoding="utf-8")
    return _drive_contexts(plan, run_dir, agents)


def resume_run(run_dir: Path, agents: dict[str, Agent]) -> dict[int, dict]:
    """Continue the stopped run in `run_dir`: per context, Restore, Prepare, then run the mutants without a result."""
    return _drive_contexts(json.loads((run_dir / "plan.json").read_text(encoding="utf-8")), run_dir, agents)


# The combined status is the first one in this order over the contexts that have a line.
COMBINE_ORDER = ("Killed", "Timeout", "RuntimeError", "Survived", "Ignored", "NoCoverage")


def _drive_contexts(plan: dict, run_dir: Path, agents: dict[str, Agent]) -> dict[int, dict]:
    """Drive each context in plan order, skipping the mutants an earlier context killed; write the combined results."""
    # A flag left by a stopped coverage run keeps the contexts instrumented after each reset.
    coverage_flag = run_dir.parents[1] / COVERAGE_FLAG
    if coverage_flag.exists():
        coverage_flag.unlink()
        for context in plan["contexts"]:
            agents[context].reset()
    by_context: dict[str, dict[int, dict]] = {}
    for context in plan["contexts"]:
        skip = {i for results in by_context.values() for i, r in results.items() if r["status"] == "Killed"}
        run = _Run(plan, run_dir / context, agents[context])
        try:
            by_context[context] = _start_or_resume(run, skip)
        except AgentError as e:
            raise type(e)(f"{context}: {e}") from e
    combined = {}
    for m in plan["mutants"]:
        lines = [(c, r[m["id"]]) for c, r in by_context.items() if m["id"] in r]
        status = min((r["status"] for _, r in lines), key=COMBINE_ORDER.index)
        contexts = [c for c, r in lines if r["status"] == status]
        if status in ("Killed", "Timeout", "RuntimeError"):
            contexts = contexts[:1]
        combined[m["id"]] = dict(lines)[contexts[0]] | {"context": ",".join(contexts)}
    (run_dir / "results.jsonl").write_text("".join(json.dumps(r) + "\n" for r in combined.values()), encoding="utf-8")
    return combined


def _start_or_resume(run: _Run, skip: set[int]) -> dict[int, dict]:
    """Start the context, resume it, or (once it wrote `done`) read its results without arming it."""
    done = run.dir / "done"
    if done.exists():
        return {r["mutantId"]: r for r in read_jsonl(run.dir / "results.jsonl")}
    if not (run.dir / "tests.json").exists():
        run.dir.mkdir(exist_ok=True)
        _check("Prepare", run.agent.prepare(run.id))
        run.generation = run.agent.generation()
        results = _drive(run, skip)
        done.touch()
        return results
    tests = json.loads((run.dir / "tests.json").read_text(encoding="utf-8"))
    try:
        run.arm()
    except AgentError as e:
        if "deployed source differs from repo" in str(e):
            raise AgentError(f"{e}; start a new run") from e
        raise
    results = _drive(run, skip, tests)
    done.touch()
    return results


def _drive(run: _Run, skip: set[int], tests: list[str] | None = None) -> dict[int, dict]:
    """Run a prepared run; Restore after it, or after an error unless the game may be hung."""
    agent, run_id, run_dir = run.agent, run.id, run.dir
    try:
        # Resume only: Prepare rewrote tests.json, so restore the saved list for the next resume before refusing.
        if tests is not None and json.loads((run_dir / "tests.json").read_text(encoding="utf-8")) != tests:
            (run_dir / "tests.json").write_text(json.dumps(tests), encoding="utf-8")
            raise AgentError("tests changed since the run started; start a new run")
        _run_agent(run, skip)
    except GameUnresponsive:
        raise  # the game may be hung; resume calls Restore, then Prepare
    except AgentError as e:
        try:
            status = agent.restore(run_id)
        except AgentError as restore_error:
            status = str(restore_error)
        if status != "ok":
            raise AgentError(f"{e}; Restore: {status}") from e
        raise
    _check("Restore", agent.restore(run_id))
    return {r["mutantId"]: r for r in read_jsonl(run_dir / "results.jsonl")}


def summarize(plan: dict, results: dict[int, dict]) -> str:
    lines = [f"{results[m['id']]['status']:<12} {results[m['id']]['context']:<13} {format_mutant(plan, m)}"
             for m in plan["mutants"]]
    counts = {s: sum(r["status"] == s for r in results.values()) for s in STATUSES}
    lines.append(", ".join(f"{s} {n}" for s, n in counts.items()))
    lines += ignored_per_file(plan)
    detected = counts["Killed"] + counts["Timeout"]
    tested = detected + counts["Survived"]
    lines.append(f"Score: {100 * detected / tested:.1f}%" if tested else "Score: n/a (no tested mutants)")
    lines.append(f"Test filter: {json.dumps(plan['testFilter'])}")
    survivors = [m for m in plan["mutants"] if results[m["id"]]["status"] == "Survived"]
    if survivors:
        lines.append("Survivors (survived the selected tests):")
        lines += [f"  {format_mutant(plan, m)}" for m in survivors]
    stopped = [m for m in plan["mutants"] if results[m["id"]].get("resume")]
    if stopped:
        lines.append("Timeout at resume (running when the run stopped):")
        lines += [f"  {format_mutant(plan, m)}" for m in stopped]
    return "\n".join(lines)


def cmd_run(args) -> int:
    config = load_config(Path(args.config), args.group, args.context)
    root = se_user_root()
    plan, chunks = build_plan(config, next_run_id(root))
    try:
        console = Console()
        try:
            results = run_plan(plan, chunks, root, {c: ConsoleAgent(console, c) for c in plan["contexts"]})
        finally:
            console.close()
    except AgentError as e:
        print(f"error: {e}")
        return 1
    print(summarize(plan, results))
    print(f"results: {root / 'DribbleSpecMutation' / plan['runId'] / 'results.jsonl'}")
    return 0


def cmd_resume(args) -> int:
    run_dir = se_user_root() / "DribbleSpecMutation" / args.run_id
    if not (run_dir / "plan.json").exists():
        print(f"error: no run {args.run_id} in {run_dir.parent}")
        return 1
    plan = json.loads((run_dir / "plan.json").read_text(encoding="utf-8"))
    try:
        console = Console()
        try:
            results = resume_run(run_dir, {c: ConsoleAgent(console, c) for c in plan["contexts"]})
        finally:
            console.close()
    except AgentError as e:
        print(f"error: {e}")
        return 1
    print(summarize(plan, results))
    print(f"results: {run_dir / 'results.jsonl'}")
    return 0
