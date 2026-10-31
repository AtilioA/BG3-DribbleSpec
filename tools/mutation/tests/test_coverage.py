import pytest

from dribblespec_mutate import build_plan, load_config
from dribblespec_mutate.coverage import lcov, line_counts, run_coverage, source_file, summarize
from dribblespec_mutate.run import AgentError, write_run
from test_cli import write_project
from test_run import FakeAgent


class LinesAgent(FakeAgent):
    """Test `t` hits the given probes; `u` hits none."""

    def __init__(self, root, context, probes):
        super().__init__(root, context=context)
        self.probes = probes

    def dry_run(self, run_id, test_ids):
        self.calls.append(f"DryRun {test_ids}")
        for test in test_ids:
            self._append("coverage.jsonl", {"test": test, "status": "passed", "durationMs": 1, "steps": 1, "hits": [],
                                            "lines": self.probes if test == "t" else []})
        return self.statuses["DryRun"]


def _plan(tmp_path, contexts=("server",)):
    plan, chunks = build_plan(load_config(write_project(tmp_path, contexts=list(contexts))), "r1", probes=True)
    return plan, chunks


def test_probe_ids_continue_across_files_and_map_to_lines(tmp_path):
    plan, chunks = _plan(tmp_path)
    # Files are sorted: A.lua (`function A.g(x) return x >= 2 end`), then B.lua (return on line 3).
    assert [(f["path"], f["probes"], f["unmeasured"]) for f in plan["files"]] == [
        ("Shared/A.lua", [[1, 2]], [1]), ("Shared/B.lua", [[2, 3]], [1, 2])]
    assert "__M.L(2); return" in chunks["DribbleSpecMutation/r1/2.lua"]


def test_coverage_merges_contexts_and_writes_lcov_and_summary(tmp_path):
    plan, chunks = _plan(tmp_path, ("server", "client"))
    run_dir = write_run(plan, chunks, tmp_path)
    agents = {"server": LinesAgent(tmp_path, "server", [1]), "client": LinesAgent(tmp_path, "client", [1])}
    counts = line_counts(plan, run_coverage(plan, run_dir, agents))

    assert agents["server"].calls == ["Prepare", "DryRun ['t']", "DryRun ['u']", "Restore"]
    assert lcov(plan, counts, {1: "src/A.lua", 2: "src/B.lua"}) == (
        "TN:r1\n"
        "SF:src/A.lua\nDA:2,2\nLF:1\nLH:1\nend_of_record\n"
        "SF:src/B.lua\nDA:3,0\nLF:1\nLH:0\nend_of_record\n")
    assert summarize(plan, counts) == (
        "Shared/A.lua: 1/1 lines covered (100.0%), 1 not measured\n"
        "Shared/B.lua: 0/1 lines covered (0.0%), 2 not measured\n"
        "Total: 1/2 lines covered (50.0%), 3 not measured")


def test_coverage_restores_and_names_the_context_on_a_dry_run_error(tmp_path):
    plan, chunks = _plan(tmp_path)
    run_dir = write_run(plan, chunks, tmp_path)
    agent = FakeAgent(tmp_path, dry_run_status="error: test failed in dry run: t")
    with pytest.raises(AgentError, match="^server: DryRun: error: test failed in dry run: t$"):
        run_coverage(plan, run_dir, {"server": agent})
    assert agent.calls[-1] == "Restore"


def test_source_file_is_relative_to_the_git_root(tmp_path):
    (tmp_path / ".git").mkdir()
    (tmp_path / "Mods").mkdir()
    assert source_file(tmp_path / "Mods" / "A.lua") == "Mods/A.lua"
