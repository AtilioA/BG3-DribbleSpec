import json

import pytest

from dribblespec_mutate import run
from dribblespec_mutate.run import (MAX_EXPRESSION, AgentError, Console, ConsoleAgent, EvalOutcomeUnknown, decode_result,
                                    lua_str, run_plan, summarize)

PLAN = {
    "runId": "r1", "contexts": ["server"], "testFilter": {"tags": ["validators"]},
    "files": [{"index": 1, "path": "F.lua"}],
    "mutants": [
        {"id": 1, "file": 1, "line": 3, "operator": "RelationalBoundary", "original": "<", "replacement": "<="},
        {"id": 2, "file": 1, "line": 3, "operator": "RelationalBoundary", "original": "<", "replacement": ">="},
        {"id": 3, "file": 1, "line": 9, "operator": "RelationalBoundary", "original": ">", "replacement": ">="},
        {"id": 4, "file": 1, "line": 12, "operator": "RelationalBoundary", "original": ">", "replacement": "<=",
         "ignoredReason": "static"},
    ],
}
RESULT_KEYS = {"mutantId", "status", "killedBy", "passed", "failed", "skipped", "durationMs", "attempt"}


class FakeAgent:
    """Implements the agent protocol over files: test `t` hits mutants 1 and 2 and kills mutant 2."""

    def __init__(self, root, prepare_status="ok", context="server", dry_run_status="ok", restore_status="ok"):
        self.dir = root / "DribbleSpecMutation" / "r1" / context
        self.statuses = {"Prepare": prepare_status, "DryRun": dry_run_status, "Restore": restore_status}
        self.calls = []
        self.tests = ["t", "u"]
        self.coverage = {"t": [1, 2], "u": []}
        self.duration_ms = 1
        self.gen = 1
        self.skipped = {}  # test -> skip reason
        self.fails_together = set()  # a checkpoint set containing all of these fails them all
        self.checkpoint_sets = []
        self.killed = {2}
        self.pollutes = set()  # a mutant here leaves shared state dirty until a reset
        self.dirty = False  # every checkpoint set fails and every mutant is Killed

    def _append(self, name, record):
        with open(self.dir / name, "a", encoding="utf-8") as f:
            f.write(json.dumps(record) + "\n")

    def generation(self):
        return self.gen

    def prepare(self, run_id):
        self.calls.append("Prepare")
        (self.dir / "tests.json").write_text(json.dumps(self.tests))
        return self.statuses["Prepare"]

    def dry_run(self, run_id, test_ids):
        self.calls.append(f"DryRun {test_ids}")
        for test in test_ids:
            if test in self.skipped:
                self._append("coverage.jsonl", {"test": test, "status": "skipped", "durationMs": self.duration_ms,
                                                "steps": 0, "hits": [], "skipReason": self.skipped[test]})
            elif test in self.coverage:
                self._append("coverage.jsonl", {"test": test, "status": "passed", "durationMs": self.duration_ms,
                                                "steps": 3, "hits": self.coverage[test]})
        return self.statuses["DryRun"]

    def checkpoint(self, run_id, sets):
        self.calls.append(f"Checkpoint {sets}")
        self.checkpoint_sets += [tests for _, tests in sets]
        for index, tests in sets:
            failed = tests if self.dirty or self.fails_together and self.fails_together <= set(tests) else []
            self._append("checkpoint.jsonl", {"set": index, "status": "failed" if failed else "passed",
                                              "failed": failed, "durationMs": self.duration_ms})
        return "ok"

    def run_mutant(self, run_id, mutant_id, test_ids, attempt):
        self.calls.append(f"RunMutant {mutant_id} {test_ids}" + (f" attempt {attempt}" if attempt != 1 else ""))
        status = self.status_of(mutant_id, attempt)
        killed = status == "Killed"
        if mutant_id in self.pollutes:
            self.dirty = True
        self._append("results.jsonl", {"mutantId": mutant_id, "status": status,
                                       "killedBy": ["t"] if killed else [], "passed": 0 if killed else 1,
                                       "failed": 1 if killed else 0, "skipped": 0, "durationMs": 1,
                                       "attempt": attempt})
        return "ok"

    def status_of(self, mutant_id, attempt):
        return "Killed" if mutant_id in self.killed or self.dirty else "Survived"

    def reset(self):
        self.calls.append("Reset")
        self.dirty = False
        self.gen += 1

    def restore(self, run_id):
        self.calls.append("Restore")
        return self.statuses["Restore"]


def test_run_classifies_each_mutant_and_restores(tmp_path):
    agent = FakeAgent(tmp_path)
    results = run_plan(PLAN, {"DribbleSpecMutation/r1/1.lua": "chunk"}, tmp_path, {"server": agent})

    assert {i: r["status"] for i, r in results.items()} == {1: "Survived", 2: "Killed", 3: "NoCoverage", 4: "Ignored"}
    assert results[2]["killedBy"] == ["t"]
    assert agent.calls == ["Prepare", "DryRun ['t']", "DryRun ['u']", "Checkpoint [(1, ('t',))]", "RunMutant 1 ['t']",
                           "RunMutant 2 ['t']", "Checkpoint [(2, ('t',))]", "Restore"]
    assert (tmp_path / "DribbleSpecMutation/r1/1.lua").read_text() == "chunk"
    assert json.loads((tmp_path / "DribbleSpecMutation/r1/plan.json").read_text())["runId"] == "r1"


def test_results_file_has_a_full_line_for_every_mutant_including_host_statuses(tmp_path):
    run_plan(PLAN, {}, tmp_path, {"server": FakeAgent(tmp_path)})
    lines = [json.loads(line) for line in (tmp_path / "DribbleSpecMutation/r1/server/results.jsonl").read_text().splitlines()]

    assert all(RESULT_KEYS <= set(line) for line in lines)
    assert {line["mutantId"]: line["status"] for line in lines} == {1: "Survived", 2: "Killed", 3: "NoCoverage",
                                                                    4: "Ignored"}
    # Host lines are appended after DryRun, before the agent's RunMutant lines.
    assert [line["mutantId"] for line in lines] == [3, 4, 1, 2]
    assert lines[1] == {"mutantId": 4, "status": "Ignored", "message": "static", "killedBy": [], "passed": 0,
                         "failed": 0, "skipped": 0, "durationMs": 0, "attempt": 1}


def test_summary_lists_counts_score_filter_ignored_ratio_and_survivors(tmp_path):
    results = run_plan(PLAN, {}, tmp_path, {"server": FakeAgent(tmp_path)})
    summary = summarize(PLAN, results).splitlines()

    assert "Killed 1, Survived 1, NoCoverage 1, Timeout 0, RuntimeError 0, Ignored 1" in summary
    assert "F.lua: 1 of 4 ignored" in summary
    assert "Score: 50.0%" in summary
    assert 'Test filter: {"tags": ["validators"]}' in summary
    assert summary[-1] == "  F.lua:3 RelationalBoundary < -> <="


def test_prepare_error_stops_the_run_before_any_test(tmp_path):
    agent = FakeAgent(tmp_path, prepare_status="error: deployed source differs from repo: F.lua")
    with pytest.raises(AgentError, match="deployed source differs from repo: F.lua"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls == ["Prepare"]


def test_dry_run_error_still_restores(tmp_path):
    agent = FakeAgent(tmp_path, dry_run_status="error: test failed in dry run: t")
    with pytest.raises(AgentError, match="test failed in dry run: t"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls[-1] == "Restore"


def test_restore_error_keeps_the_original_error(tmp_path):
    agent = FakeAgent(tmp_path, dry_run_status="error: test failed in dry run: t", restore_status="error: boom")
    with pytest.raises(AgentError, match="test failed in dry run: t") as info:
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert "Restore: error: boom" in str(info.value)


def test_a_restore_eval_failure_keeps_the_original_error(tmp_path):
    class NotReady(FakeAgent):
        def restore(self, run_id):
            raise AgentError("Restore eval failed: not_ready")

    agent = NotReady(tmp_path, dry_run_status="error: test failed in dry run: t")
    with pytest.raises(AgentError, match="test failed in dry run: t.*Restore eval failed: not_ready"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})


def test_last_result_line_wins_and_a_truncated_last_line_is_ignored(tmp_path):
    class Rerun(FakeAgent):
        def run_mutant(self, run_id, mutant_id, test_ids, attempt):
            super().run_mutant(run_id, mutant_id, test_ids, attempt)
            if mutant_id == 2:
                self._append("results.jsonl", {"mutantId": 1, "status": "Killed", "killedBy": ["t"], "attempt": 2})
                with open(self.dir / "results.jsonl", "a") as f:
                    f.write('{"mutantId": 2, "sta')
            return "ok"

    results = run_plan(PLAN, {}, tmp_path, {"server": Rerun(tmp_path)})
    assert (results[1]["status"], results[1]["attempt"]) == ("Killed", 2)
    assert results[2]["status"] == "Killed"


class LateLine(FakeAgent):
    """Mutant 1's eval (or DryRun of `u`) misses its deadline; its line appears on the `line_at`-th later status read."""

    def __init__(self, root, line_at=2, gen_change_at=None, late_dry_run=False, truncate=False):
        super().__init__(root)
        self.truncate = truncate
        self.line_at, self.gen_change_at, self.late_dry_run = line_at, gen_change_at, late_dry_run
        self.pending, self.reads = None, 0

    def generation(self):
        if self.pending:
            self.reads += 1
            if self.reads == self.gen_change_at:
                self.gen = 2
            if self.reads == self.line_at:
                self.calls.append(f"line {self.pending}")
                if self.pending == "u":
                    self._append("coverage.jsonl", {"test": "u", "status": "passed", "durationMs": 1, "steps": 0,
                                                    "hits": []})
                else:
                    self._append("results.jsonl", {"mutantId": 1, "status": "Killed", "killedBy": ["t"],
                                                   "passed": 0, "failed": 1, "skipped": 0, "durationMs": 1,
                                                   "attempt": 1})
                self.pending = None
        return self.gen

    def dry_run(self, run_id, test_ids):
        if not (self.late_dry_run and test_ids == ["u"]):
            return super().dry_run(run_id, test_ids)
        self.calls.append(f"DryRun {test_ids}")
        self.pending = "u"
        raise EvalOutcomeUnknown("DryRun eval outcome unknown: backend_attach_timeout")

    def run_mutant(self, run_id, mutant_id, test_ids, attempt):
        if mutant_id != 1 or attempt != 1 or self.late_dry_run:
            return super().run_mutant(run_id, mutant_id, test_ids, attempt)
        self.calls.append(f"RunMutant 1 {test_ids}")
        if self.truncate:
            with open(self.dir / "results.jsonl", "a") as f:
                f.write('{"mutantId": 1, "sta')
        self.pending = 1
        raise EvalOutcomeUnknown("RunMutant eval outcome unknown: backend_attach_timeout")


@pytest.fixture
def no_sleep(monkeypatch):
    monkeypatch.setattr(run.time, "sleep", lambda _s: None)


def test_a_late_line_after_a_missed_deadline_keeps_the_agent_status(tmp_path, no_sleep):
    agent = LateLine(tmp_path)
    results = run_plan(PLAN, {}, tmp_path, {"server": agent})

    assert results[1]["status"] == "Killed"
    assert agent.calls[-5:] == ["RunMutant 1 ['t']", "line 1", "RunMutant 2 ['t']", "Checkpoint [(2, ('t',))]", "Restore"]


def test_a_late_coverage_line_after_a_missed_dry_run_deadline_continues_the_run(tmp_path, no_sleep):
    agent = LateLine(tmp_path, late_dry_run=True)
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls[:6] == ["Prepare", "DryRun ['t']", "DryRun ['u']", "line u", "Checkpoint [(1, ('t',))]",
                              "RunMutant 1 ['t']"]


def test_no_line_past_the_wait_bound_records_timeout_and_stops_without_restore(tmp_path, no_sleep, monkeypatch):
    monkeypatch.setattr(run, "LATE_LINE_WAIT_S", 0)
    agent = LateLine(tmp_path, line_at=None, truncate=True)
    with pytest.raises(AgentError, match="dribblespec-mutate resume r1"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})

    lines = run.read_jsonl(tmp_path / "DribbleSpecMutation/r1/server/results.jsonl")
    assert lines[-1]["mutantId"] == 1 and lines[-1]["status"] == "Timeout"
    assert agent.calls[-1] == "RunMutant 1 ['t']"


def test_the_wait_bound_counts_from_the_send_time(tmp_path, no_sleep, monkeypatch):
    clock = iter(range(0, 1000, 30))
    monkeypatch.setattr(run.time, "monotonic", lambda: next(clock))
    agent = LateLine(tmp_path, line_at=None)
    with pytest.raises(AgentError, match=r"no line after the eval deadline \(game hung or batch failed\)"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    # Sent at 0; reads at 30 and 60 reach the 60 s bound.
    assert agent.reads == 2


def test_a_truncated_tail_is_replaced_by_the_host_timeout_line(tmp_path, no_sleep, monkeypatch):
    monkeypatch.setattr(run, "LATE_LINE_WAIT_S", 0)
    with pytest.raises(AgentError):
        run_plan(PLAN, {}, tmp_path, {"server": LateLine(tmp_path, line_at=None, truncate=True)})

    text = (tmp_path / "DribbleSpecMutation/r1/server/results.jsonl").read_text()
    assert '{"mutantId": 1, "sta{' not in text and '"sta\n' not in text
    assert text.endswith("\n") and json.loads(text.splitlines()[-1])["status"] == "Timeout"


def test_a_corrupt_middle_line_is_a_clear_error(tmp_path):
    path = tmp_path / "r.jsonl"
    path.write_text('{"a": 1}\n{"mutantId": 2, "sta\n{"b": 2}\n')
    with pytest.raises(AgentError, match="line 2 is not valid JSON"):
        run.read_jsonl(path)


def test_a_generation_change_while_a_line_is_pending_rearms_and_reruns_the_mutant(tmp_path, no_sleep):
    agent = LateLine(tmp_path, line_at=None, gen_change_at=3)
    results = run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls[4:8] == ["RunMutant 1 ['t']", "Restore", "Prepare", "RunMutant 1 ['t'] attempt 2"]
    assert (results[1]["status"], results[1]["attempt"]) == ("Survived", 2)


def test_a_generation_change_before_a_call_rearms_first(tmp_path):
    class Restarted(FakeAgent):
        def run_mutant(self, run_id, mutant_id, test_ids, attempt):
            if mutant_id == 1:
                self.gen = 2
            return super().run_mutant(run_id, mutant_id, test_ids, attempt)

    agent = Restarted(tmp_path)
    results = run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls[4:8] == ["RunMutant 1 ['t']", "Restore", "Prepare", "RunMutant 2 ['t']"]
    assert results[2]["status"] == "Killed"


def test_a_line_written_before_the_send_does_not_end_the_wait(tmp_path, no_sleep, monkeypatch):
    # A stale mutant 1 line lands after the host lines, so the run does not count mutant 1 as done.
    append = run._append_lines
    monkeypatch.setattr(run, "_append_lines", lambda path, lines: append(
        path, lines + [{"mutantId": 1, "status": "Killed", "attempt": 1}]))
    monkeypatch.setattr(run, "LATE_LINE_WAIT_S", 0)
    with pytest.raises(run.GameUnresponsive):
        run_plan(PLAN, {}, tmp_path, {"server": LateLine(tmp_path, line_at=None)})


TWO_FILES = {**PLAN, "files": PLAN["files"] + [{"index": 2, "path": "G.lua"}],
             "mutants": [{**m, "file": 1 if m["id"] <= 2 else 2} for m in PLAN["mutants"][:3]]
             + [{"id": 4, "file": 2, "line": 12, "operator": "RelationalBoundary", "original": ">", "replacement": "<="}]}


def two_file_agent(root):
    agent = FakeAgent(root)
    agent.coverage = {"t": [1, 2, 3, 4], "u": []}
    agent.killed = {2, 4}
    return agent


def test_a_failing_file_checkpoint_resets_and_reruns_the_killed_mutants_since_the_last_pass(tmp_path):
    agent = two_file_agent(tmp_path)
    agent.pollutes = {2}
    results = run_plan(TWO_FILES, {}, tmp_path, {"server": agent})

    assert agent.calls[4:] == [
        "RunMutant 1 ['t']", "RunMutant 2 ['t']", "Checkpoint [(2, ('t',))]",
        "Reset", "Restore", "Prepare", "RunMutant 2 ['t'] attempt 2",
        "RunMutant 3 ['t']", "RunMutant 4 ['t']", "Checkpoint [(3, ('t',))]",
        "Reset", "Restore", "Prepare", "RunMutant 3 ['t'] attempt 2", "RunMutant 4 ['t'] attempt 2",
        "Restore"]
    assert {i: (r["status"], r["attempt"]) for i, r in results.items()} == {
        1: ("Survived", 1), 2: ("Killed", 2), 3: ("Survived", 2), 4: ("Killed", 2)}


def test_a_passing_file_checkpoint_reruns_nothing(tmp_path):
    agent = two_file_agent(tmp_path)
    run_plan(TWO_FILES, {}, tmp_path, {"server": agent})
    assert "Reset" not in agent.calls
    assert [c for c in agent.calls if c.startswith("Checkpoint")] == [
        "Checkpoint [(1, ('t',))]", "Checkpoint [(2, ('t',))]", "Checkpoint [(3, ('t',))]"]


class Errors(FakeAgent):
    """Mutant 1 is a RuntimeError on the attempts in `errors` and leaves state dirty."""

    def __init__(self, root, errors):
        super().__init__(root)
        self.errors = errors
        self.pollutes = {1}

    def status_of(self, mutant_id, attempt):
        return "RuntimeError" if mutant_id == 1 and attempt in self.errors else super().status_of(mutant_id, attempt)


def test_a_runtime_error_with_a_failing_checkpoint_reruns_the_mutant_once(tmp_path):
    agent = Errors(tmp_path, errors={1})
    results = run_plan(PLAN, {}, tmp_path, {"server": agent})

    assert agent.calls[4:10] == ["RunMutant 1 ['t']", "Checkpoint [(2, ('t',))]", "Reset", "Restore", "Prepare",
                                 "RunMutant 1 ['t'] attempt 2"]
    assert (results[1]["status"], results[1]["attempt"]) == ("Survived", 2)


def test_a_second_runtime_error_stays(tmp_path):
    agent = Errors(tmp_path, errors={1, 2})
    results = run_plan(PLAN, {}, tmp_path, {"server": agent})

    assert agent.calls.count("RunMutant 1 ['t'] attempt 2") == 1
    assert (results[1]["status"], results[1]["attempt"]) == ("RuntimeError", 2)


def test_a_runtime_error_with_a_passing_checkpoint_keeps_its_status(tmp_path):
    agent = Errors(tmp_path, errors={1})
    agent.pollutes = set()
    results = run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls[4:6] == ["RunMutant 1 ['t']", "Checkpoint [(2, ('t',))]"]
    assert "Reset" not in agent.calls
    assert results[1]["status"] == "RuntimeError"


def test_a_runtime_error_rerun_that_is_killed_is_not_rerun_by_the_file_checkpoint(tmp_path):
    agent = Errors(tmp_path, errors={1})
    agent.killed = {1, 2}  # attempt 2 is Killed and pollutes again, so the file checkpoint fails
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls.count("RunMutant 1 ['t'] attempt 2") == 1
    assert agent.calls.count("RunMutant 2 ['t'] attempt 2") == 1


def test_a_runtime_error_recovery_also_reruns_the_killed_mutants_before_it(tmp_path):
    class LateError(FakeAgent):
        def status_of(self, mutant_id, attempt):
            return "RuntimeError" if mutant_id == 2 and attempt == 1 else super().status_of(mutant_id, attempt)

    agent = LateError(tmp_path)
    agent.killed = {1}
    agent.pollutes = {2}
    results = run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls[4:] == ["RunMutant 1 ['t']", "RunMutant 2 ['t']", "Checkpoint [(2, ('t',))]", "Reset",
                               "Restore", "Prepare", "RunMutant 2 ['t'] attempt 2", "RunMutant 1 ['t'] attempt 2",
                               "Checkpoint [(3, ('t',))]", "Reset", "Restore", "Prepare", "Restore"]
    assert (results[1]["status"], results[1]["attempt"]) == ("Killed", 2)


class Reattach(FakeAgent):
    """Mutant 1's first `changes` sends lose their outcome and raise the generation."""

    def __init__(self, root, changes=1):
        super().__init__(root)
        self.changes = changes

    def run_mutant(self, run_id, mutant_id, test_ids, attempt):
        if mutant_id == 1 and self.changes:
            self.changes -= 1
            self.calls.append(f"RunMutant 1 {test_ids} lost")
            self.gen += 1
            raise EvalOutcomeUnknown("RunMutant eval outcome unknown")
        return super().run_mutant(run_id, mutant_id, test_ids, attempt)


@pytest.mark.parametrize("status", ["RuntimeError", "Killed"])
def test_a_generation_change_rerun_is_the_last_attempt(tmp_path, no_sleep, status):
    agent = Reattach(tmp_path)
    agent.status_of = lambda mutant_id, attempt: status if mutant_id == 1 else "Killed"
    agent.pollutes = {1}
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls.count("RunMutant 1 ['t'] attempt 2") == 1


def test_a_second_generation_change_while_a_mutant_line_is_pending_stops_the_run(tmp_path, no_sleep):
    agent = Reattach(tmp_path, changes=5)
    with pytest.raises(run.GameUnresponsive, match="resume r1"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls.count("RunMutant 1 ['t'] lost") == 2


def test_a_second_generation_change_while_a_batch_line_is_pending_stops_the_run(tmp_path, no_sleep):
    class Lost(FakeAgent):
        def dry_run(self, run_id, test_ids):
            self.calls.append("DryRun lost")
            self.gen += 1
            raise EvalOutcomeUnknown("DryRun eval outcome unknown")

    agent = Lost(tmp_path)
    with pytest.raises(run.GameUnresponsive, match="resume r1"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls.count("DryRun lost") == 2


def test_dry_run_batches_start_with_one_test_and_grow_from_measured_durations(tmp_path):
    agent = FakeAgent(tmp_path)
    agent.tests = ["a", "b", "c", "d"]
    agent.coverage = {t: [1] for t in agent.tests}
    agent.duration_ms = 4000
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert [c for c in agent.calls if c.startswith("DryRun")] == ["DryRun ['a']", "DryRun ['b', 'c']", "DryRun ['d']"]


def test_dry_run_batches_stay_at_one_test_until_a_duration_exists(tmp_path):
    agent = FakeAgent(tmp_path)
    agent.tests = ["a", "b", "c"]
    agent.coverage = {"c": [1]}
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert [c for c in agent.calls if c.startswith("DryRun")] == ["DryRun ['a']", "DryRun ['b']", "DryRun ['c']"]


def test_the_generation_baseline_is_read_after_prepare(tmp_path):
    class Reattached(FakeAgent):
        def prepare(self, run_id):
            self.gen = 2
            return super().prepare(run_id)

    assert run_plan(PLAN, {}, tmp_path, {"server": Reattached(tmp_path)})[2]["status"] == "Killed"


def test_dry_run_batches_stay_under_the_console_limit(tmp_path):
    agent = FakeAgent(tmp_path)
    agent.tests = ["x" * 17000, "y" * 17000, "z" * 17000]
    agent.coverage = {agent.tests[0]: [1]}
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert len([c for c in agent.calls if c.startswith("DryRun")]) == 3


def test_no_passed_test_after_the_last_batch_stops_the_run(tmp_path):
    agent = FakeAgent(tmp_path)
    agent.coverage = {}
    with pytest.raises(AgentError, match="no test left after dropping skipped tests"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls == ["Prepare", "DryRun ['t']", "DryRun ['u']", "Restore"]


def order_dependent_agent(root):
    """`b` and `c` fail when run together: mutant 1 is covered by [a, b], mutant 2 by [b, c]."""
    agent = FakeAgent(root)
    agent.tests = ["a", "b", "c"]
    agent.coverage = {"a": [1], "b": [1, 2], "c": [2]}
    agent.fails_together = {"b", "c"}
    return agent


def test_a_failing_set_is_excluded_and_rebuilt_sets_are_checked_until_stable(tmp_path):
    agent = order_dependent_agent(tmp_path)
    results = run_plan(PLAN, {}, tmp_path, {"server": agent})

    checkpoints = [c for c in agent.calls if c.startswith("Checkpoint")]
    assert checkpoints == ["Checkpoint [(1, ('a', 'b'))]", "Checkpoint [(2, ('b', 'c'))]", "Checkpoint [(3, ('a',))]",
                           "Checkpoint [(4, ('a',))]"]
    assert [c for c in agent.calls if c.startswith("RunMutant")] == ["RunMutant 1 ['a']"]
    assert results[2]["status"] == "Ignored" and results[2]["message"] == "order-dependent tests"
    assert results[3]["status"] == "NoCoverage"
    assert json.loads((tmp_path / "DribbleSpecMutation/r1/server/excluded.json").read_text()) == ["b", "c"]


def test_the_mutant_loop_starts_after_every_baseline_checkpoint(tmp_path):
    agent = order_dependent_agent(tmp_path)
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    last_checkpoint = max(i for i, c in enumerate(agent.calls) if c.startswith("Checkpoint [(3"))
    assert min(i for i, c in enumerate(agent.calls) if c.startswith("RunMutant")) > last_checkpoint


def test_excluding_every_covering_test_stops_the_run(tmp_path):
    agent = FakeAgent(tmp_path)
    agent.fails_together = {"t"}
    with pytest.raises(AgentError, match="every covering test failed the baseline checkpoint"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls[-1] == "Restore"


def test_skipped_tests_are_dropped_and_counted_per_reason(tmp_path, capsys):
    agent = FakeAgent(tmp_path)
    agent.tests = ["t", "s1", "s2", "s3"]
    agent.skipped = {"s1": "no party", "s2": "no party", "s3": "caf\u00e9"}
    run_plan(PLAN, {}, tmp_path, {"server": agent})

    out = capsys.readouterr().out.splitlines()
    assert out[:3] == ["Skipped at baseline: 3", "  2 no party", "  1 caf\\xe9"]
    assert "Checkpoint [(1, ('t',))]" in agent.calls


def test_every_test_skipped_at_dry_run_stops_before_any_checkpoint(tmp_path):
    agent = FakeAgent(tmp_path)
    agent.skipped = {"t": "no party", "u": "no party"}
    with pytest.raises(AgentError, match="no test left after dropping skipped tests"):
        run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert not any(c.startswith("Checkpoint") for c in agent.calls)


def test_a_set_that_passed_is_not_resent_after_other_sets_are_rebuilt(tmp_path):
    agent = order_dependent_agent(tmp_path)
    agent.coverage = {"a": [1, 3], "b": [1, 2], "c": [2]}
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    sent = agent.checkpoint_sets
    # Round 1 sends all three sets; after excluding b and c, the rebuilt sets equal the passed ('a',).
    assert sent == [("a", "b"), ("b", "c"), ("a",), ("a",)]


def test_a_broker_disconnect_is_a_clear_agent_error():
    class Disconnected(Exception):
        pass

    class Loop:
        def run(self, coro):
            coro.close()
            raise Disconnected("owner dropped the connection")

    class Session:
        async def eval(self, *args):
            pass

    console = Console.__new__(Console)
    console.loop, console.session, console.broker_disconnected = Loop(), Session(), Disconnected
    agent = ConsoleAgent(console, "client")
    with pytest.raises(AgentError, match="Restore: broker disconnected: owner dropped the connection"):
        agent.restore("r1")


@pytest.mark.parametrize("value", ['Suite "quoted" \\ name', "line\nbreak\ttab", "caf\u00e9"])
def test_lua_str_round_trips_through_lua(lua, value):
    assert lua.eval(lua_str(value)) == value


def test_decode_result_reads_the_json_the_eval_returns():
    # The broker shows a string result as the raw text in double quotes, without escaping.
    assert decode_result('"["error: \\"x\\"\\nnext"]"') == 'error: "x"\nnext'


def test_an_eval_over_the_input_limit_fails_before_sending():
    agent = ConsoleAgent.__new__(ConsoleAgent)
    with pytest.raises(AgentError, match="DryRun call is .* characters; the console limit is 32768"):
        agent.dry_run("r1", ["t" * MAX_EXPRESSION])


class Crash(FakeAgent):
    """The host process stops in RunMutant `at`, before (or after, with `after`) the agent writes its line."""

    def __init__(self, root, at, after=False, partial=False):
        super().__init__(root)
        self.at, self.after, self.partial = at, after, partial

    def run_mutant(self, run_id, mutant_id, test_ids, attempt):
        if mutant_id == self.at:
            if self.after:
                super().run_mutant(run_id, mutant_id, test_ids, attempt)
            if self.partial:
                with open(self.dir / "results.jsonl", "a") as f:
                    f.write('{"mutantId": 2, "sta')
            raise KeyboardInterrupt
        return super().run_mutant(run_id, mutant_id, test_ids, attempt)


def crash_then_resume(tmp_path, plan=PLAN, **crash):
    with pytest.raises(KeyboardInterrupt):
        run_plan(plan, {}, tmp_path, {"server": Crash(tmp_path, **crash)})
    agent = FakeAgent(tmp_path)
    return agent, run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})


def test_resume_records_the_in_flight_mutant_as_a_resume_timeout_and_keeps_earlier_results(tmp_path):
    agent, results = crash_then_resume(tmp_path, at=2)
    assert agent.calls == ["Restore", "Prepare", "Checkpoint [(2, ('t',))]", "Restore"]
    assert results[1]["status"] == "Survived"
    assert (results[2]["status"], results[2]["resume"]) == ("Timeout", True)
    assert {i: r["status"] for i, r in results.items() if i > 2} == {3: "NoCoverage", 4: "Ignored"}


def test_resume_keeps_the_result_of_an_in_flight_mutant_that_has_one(tmp_path):
    _, results = crash_then_resume(tmp_path, at=2, after=True)
    assert results[2]["status"] == "Killed" and "resume" not in results[2]


def test_resume_runs_the_mutants_without_a_result_and_skips_the_baseline(tmp_path):
    agent = two_file_agent(tmp_path)
    with pytest.raises(KeyboardInterrupt):
        crash = Crash(tmp_path, at=2)
        crash.coverage, crash.killed = agent.coverage, agent.killed
        run_plan(TWO_FILES, {}, tmp_path, {"server": crash})
    results = run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})
    assert agent.calls == ["Restore", "Prepare", "Checkpoint [(2, ('t',))]", "RunMutant 3 ['t']", "RunMutant 4 ['t']",
                           "Checkpoint [(3, ('t',))]", "Restore"]
    assert {i: r["status"] for i, r in results.items()} == {1: "Survived", 2: "Timeout", 3: "Survived", 4: "Killed"}


def test_resume_drops_a_truncated_tail_before_it_appends(tmp_path):
    _, results = crash_then_resume(tmp_path, at=2, partial=True)
    assert results[2]["status"] == "Timeout"
    text = (tmp_path / "DribbleSpecMutation/r1/server/results.jsonl").read_text()
    assert '"sta{' not in text


def test_the_in_flight_mutant_and_attempt_are_in_current_json(tmp_path):
    with pytest.raises(KeyboardInterrupt):
        run_plan(PLAN, {}, tmp_path, {"server": Crash(tmp_path, at=2)})
    assert json.loads((tmp_path / "DribbleSpecMutation/r1/server/current.json").read_text()) == {"mutantId": 2, "attempt": 1}


def test_resume_after_a_stop_in_the_baseline_runs_the_baseline_again(tmp_path):
    class StopInDryRun(FakeAgent):
        def dry_run(self, run_id, test_ids):
            super().dry_run(run_id, test_ids)
            if test_ids == ["u"]:
                raise KeyboardInterrupt
            return "ok"

    with pytest.raises(KeyboardInterrupt):
        run_plan(PLAN, {}, tmp_path, {"server": StopInDryRun(tmp_path)})
    agent = FakeAgent(tmp_path)
    results = run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})
    assert agent.calls[:5] == ["Restore", "Prepare", "DryRun ['t']", "DryRun ['u']", "Checkpoint [(1, ('t',))]"]
    assert {i: r["status"] for i, r in results.items()} == {1: "Survived", 2: "Killed", 3: "NoCoverage", 4: "Ignored"}


def test_resume_stops_when_the_tests_changed(tmp_path):
    with pytest.raises(KeyboardInterrupt):
        run_plan(PLAN, {}, tmp_path, {"server": Crash(tmp_path, at=2)})
    agent = FakeAgent(tmp_path)
    agent.tests = ["t", "v"]
    with pytest.raises(AgentError, match="tests changed since the run started; start a new run"):
        run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})
    assert agent.calls[-1] == "Restore"


def test_the_summary_lists_resume_timeouts_in_their_own_section(tmp_path):
    _, results = crash_then_resume(tmp_path, at=2)
    summary = summarize(PLAN, results).splitlines()
    i = summary.index("Timeout at resume (running when the run stopped):")
    assert summary[i + 1] == "  F.lua:3 RelationalBoundary < -> >="


def test_resume_with_patches_still_active_restores_before_prepare(tmp_path):
    class Patched(FakeAgent):
        active = True  # the host stopped; the game kept the patches

        def prepare(self, run_id):
            if self.active:
                return "error: patches are active; call Restore first"
            self.active = True
            return super().prepare(run_id)

        def restore(self, run_id):
            self.active = False
            return super().restore(run_id)

    with pytest.raises(KeyboardInterrupt):
        run_plan(PLAN, {}, tmp_path, {"server": Crash(tmp_path, at=2)})
    results = run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": Patched(tmp_path)})
    assert results[1]["status"] == "Survived"


def test_two_resumes_in_a_row_both_refuse_changed_tests(tmp_path):
    with pytest.raises(KeyboardInterrupt):
        run_plan(PLAN, {}, tmp_path, {"server": Crash(tmp_path, at=2)})
    for _ in range(2):
        agent = FakeAgent(tmp_path)
        agent.tests = ["t", "v"]
        with pytest.raises(AgentError, match="tests changed since the run started"):
            run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})


def test_resume_refuses_a_changed_source_with_a_new_run_hint(tmp_path):
    with pytest.raises(KeyboardInterrupt):
        run_plan(PLAN, {}, tmp_path, {"server": Crash(tmp_path, at=2)})
    agent = FakeAgent(tmp_path, prepare_status="error: deployed source differs from repo: F.lua")
    with pytest.raises(AgentError, match="differs from repo: F.lua; start a new run"):
        run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})


def crash_two_files(tmp_path, at, after=False, status_of=None, killed=(2, 4)):
    crash = Crash(tmp_path, at=at, after=after)
    crash.coverage, crash.killed = {"t": [1, 2, 3, 4], "u": []}, set(killed)
    if status_of:
        crash.status_of = status_of
    with pytest.raises(KeyboardInterrupt):
        run_plan(TWO_FILES, {}, tmp_path, {"server": crash})
    return two_file_agent(tmp_path)


def test_resume_reruns_the_killed_mutants_of_the_unfinished_file_when_its_checkpoint_fails(tmp_path):
    # Mutant 1 is Killed at attempt 1, then the host stops in mutant 2; the game state is dirty.
    agent = crash_two_files(tmp_path, at=2, killed=(1, 2, 4))
    agent.dirty = True
    results = run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})
    assert agent.calls[2:7] == ["Checkpoint [(2, ('t',))]", "Reset", "Restore", "Prepare", "RunMutant 1 ['t'] attempt 2"]
    assert results[1]["attempt"] == 2


def test_resume_runs_the_unfinished_file_checkpoint_even_with_no_mutant_left(tmp_path):
    agent = crash_two_files(tmp_path, at=2, after=True)
    run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})
    assert agent.calls[2] == "Checkpoint [(2, ('t',))]"


def test_resume_gives_an_in_flight_runtime_error_its_once_only_rerun(tmp_path):
    def status_of(mutant_id, attempt):
        return "RuntimeError" if mutant_id == 1 else ("Killed" if mutant_id in {2, 4} else "Survived")

    agent = crash_two_files(tmp_path, at=1, after=True, status_of=status_of)
    agent.dirty = True
    results = run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": agent})
    assert agent.calls[2:7] == ["Checkpoint [(2, ('t',))]", "Reset", "Restore", "Prepare", "RunMutant 1 ['t'] attempt 2"]
    assert (results[1]["status"], results[1]["attempt"]) == ("Survived", 2)


def test_appending_after_a_partial_tail_keeps_the_complete_lines(tmp_path):
    path = tmp_path / "r.jsonl"
    path.write_bytes(b'{"a": 1}\n{"b": 2}\n{"mutantId": 2, "sta')
    run._append_lines(path, [{"c": 3}])
    assert path.read_bytes() == b'{"a": 1}\n{"b": 2}\n{"c": 3}\n'


TWO_CONTEXTS = PLAN | {"contexts": ["server", "client"]}


def two_context_agents(tmp_path):
    server, client = FakeAgent(tmp_path), FakeAgent(tmp_path, context="client")
    client.coverage, client.killed = {"t": [1, 2, 3], "u": []}, {1}
    return server, client


def test_each_context_prepares_and_dry_runs_and_runs_only_the_mutants_no_earlier_context_killed(tmp_path):
    server, client = two_context_agents(tmp_path)
    results = run_plan(TWO_CONTEXTS, {}, tmp_path, {"server": server, "client": client})

    assert [c for c in server.calls if c.startswith("RunMutant")] == ["RunMutant 1 ['t']", "RunMutant 2 ['t']"]
    assert client.calls == ["Prepare", "DryRun ['t']", "DryRun ['u']", "Checkpoint [(1, ('t',))]",
                            "RunMutant 1 ['t']", "RunMutant 3 ['t']", "Checkpoint [(2, ('t',))]", "Restore"]
    assert {i: (r["status"], r["context"]) for i, r in results.items()} == {
        1: ("Killed", "client"), 2: ("Killed", "server"), 3: ("Survived", "client"), 4: ("Ignored", "server,client")}
    lines = run.read_jsonl(tmp_path / "DribbleSpecMutation/r1/results.jsonl")
    assert [(r["mutantId"], r["context"]) for r in lines] == [(1, "client"), (2, "server"), (3, "client"),
                                                             (4, "server,client")]


def test_a_client_runtime_error_wins_over_a_server_survivor_and_no_coverage_needs_every_context(tmp_path):
    server, client = two_context_agents(tmp_path)
    client.status_of = lambda mutant_id, attempt: "RuntimeError" if mutant_id == 1 else "Survived"
    client.coverage = {"t": [1], "u": []}
    results = run_plan(TWO_CONTEXTS, {}, tmp_path, {"server": server, "client": client})
    assert (results[1]["status"], results[1]["context"]) == ("RuntimeError", "client")
    assert (results[3]["status"], results[3]["context"]) == ("NoCoverage", "server,client")


def test_a_polluted_client_resets_only_the_client(tmp_path):
    server, client = two_context_agents(tmp_path)
    client.pollutes = {3}
    run_plan(TWO_CONTEXTS, {}, tmp_path, {"server": server, "client": client})
    assert "Reset" in client.calls and "Reset" not in server.calls


def test_a_context_error_names_the_context(tmp_path):
    server, client = two_context_agents(tmp_path)
    client.statuses["DryRun"] = "error: test failed in dry run: t"
    with pytest.raises(AgentError, match="^client: DryRun: error: test failed in dry run: t"):
        run_plan(TWO_CONTEXTS, {}, tmp_path, {"server": server, "client": client})


def test_resume_in_the_client_keeps_the_finished_server_results(tmp_path):
    server, client = two_context_agents(tmp_path)
    crash = Crash(tmp_path, at=3)
    crash.dir, crash.coverage, crash.killed = client.dir, client.coverage, client.killed
    with pytest.raises(KeyboardInterrupt):
        run_plan(TWO_CONTEXTS, {}, tmp_path, {"server": server, "client": crash})
    server, client = two_context_agents(tmp_path)
    results = run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": server, "client": client})
    assert server.calls == []
    assert (results[3]["status"], results[3]["context"]) == ("Timeout", "client")
    assert (results[2]["status"], results[2]["context"]) == ("Killed", "server")


def test_server_ignored_and_client_survived_is_survived(tmp_path):
    server, client = two_context_agents(tmp_path)
    server.coverage, server.fails_together = {"t": [1, 2], "u": [3]}, {"u"}
    results = run_plan(TWO_CONTEXTS, {}, tmp_path, {"server": server, "client": client})
    assert (results[3]["status"], results[3]["context"]) == ("Survived", "client")


@pytest.mark.parametrize("client_kills, expected", [(True, ("Killed", "client")), (False, ("Timeout", "server"))])
def test_a_server_resume_timeout_then_the_client_result(tmp_path, client_kills, expected):
    with pytest.raises(KeyboardInterrupt):
        run_plan(TWO_CONTEXTS, {}, tmp_path, {"server": Crash(tmp_path, at=2), "client": FakeAgent(tmp_path, context="client")})
    client = FakeAgent(tmp_path, context="client")
    client.killed = {2} if client_kills else set()
    results = run.resume_run(tmp_path / "DribbleSpecMutation" / "r1", {"server": FakeAgent(tmp_path), "client": client})
    assert (results[2]["status"], results[2]["context"]) == expected


def test_a_stale_coverage_flag_is_deleted_and_the_contexts_reset_before_the_run(tmp_path):
    (tmp_path / "DribbleSpecCoverage").mkdir()
    (tmp_path / "DribbleSpecCoverage/active.json").write_text("{}")
    agent = FakeAgent(tmp_path)
    run_plan(PLAN, {}, tmp_path, {"server": agent})
    assert agent.calls[:2] == ["Reset", "Prepare"]
    assert not (tmp_path / "DribbleSpecCoverage/active.json").exists()
