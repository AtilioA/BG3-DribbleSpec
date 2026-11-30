import json
from pathlib import Path

import pytest

from dribblespec_coverage import ConfigError, build_plan, lcov, line_counts, load_config, source_file, summarize
from dribblespec_coverage.run import AgentError, clear_stale_flag, run_coverage

LUA = Path("Mods/Folder/ScriptExtender/Lua")


def write_project(tmp_path: Path, **config) -> Path:
    lua = tmp_path / LUA
    (lua / "Shared" / "Tests").mkdir(parents=True)
    (lua / "BootstrapServer.lua").write_text("Ext.Require('Shared/A.lua')\n")
    (lua / "Shared" / "A.lua").write_text("A = {}\nfunction A.f(x)\n  return x\nend\n")
    (lua / "Shared" / "Tests" / "A.test.lua").write_text("x = 1\n")
    (tmp_path / LUA.parent / "Config.json").write_text('{"ModTable": "M"}', encoding="utf-8-sig")
    path = tmp_path / "dribblespec.config.json"
    coverage = {k: config.pop(k) for k in ("include", "testFilter") if k in config}
    path.write_text(json.dumps({"mod": "Mods/Folder", "coverage": coverage, **config}))
    return path


class FakeAgent:
    """Load reports the bootstrap and A.lua's top level; test `t` runs A.f; `u` runs nothing."""

    def __init__(self, root: Path, context: str, flag_seen: list):
        self.root, self.context, self.flag_seen = root, context, flag_seen
        self.calls, self.gen, self.load_status = [], 1, "ok"

    def _dir(self, run_id):
        return self.root / "DribbleSpecCoverage" / run_id / self.context

    def _append(self, run_id, record):
        with open(self._dir(run_id) / "coverage.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(record) + "\n")

    def generation(self):
        return self.gen

    def reset(self):
        self.calls.append("Reset")
        self.flag_seen.append((self.root / "DribbleSpecCoverage/active.json").exists())
        self.gen += 1

    def load(self, run_id):
        self.calls.append("Load")
        (self._dir(run_id) / "tests.json").write_text(json.dumps(["t", "u"]))
        self._append(run_id, {"test": "load", "files": [1, 2], "lines": [1, 2, 3]})
        return self.load_status

    def run(self, run_id, test_ids):
        self.calls.append(f"Run {test_ids}")
        for t in test_ids:
            self._append(run_id, {"test": t, "status": "passed", "durationMs": 1, "lines": [4] if t == "t" else []})
        return "ok"


def test_config_defaults_and_exclude(tmp_path):
    config = load_config(write_project(tmp_path, exclude=["**/Tests/**"]))
    assert (config.include, config.contexts, config.testFilter) == (["**/*.lua"], ["server", "client"], {})
    plan, chunks = build_plan(config, "r1")
    assert [f["path"] for f in plan["files"]] == ["BootstrapServer.lua", "Shared/A.lua"]
    assert [f["probes"] for f in plan["files"]] == [[[1, 1]], [[2, 1], [3, 2], [4, 3]]]
    assert (plan["modTable"], plan["modDirectory"]) == ("M", "Folder")
    assert "__C.L(4); return x" in chunks["DribbleSpecCoverage/r1/2.lua"]


@pytest.mark.parametrize("config", [{"include": "x"}, {"contexts": []}, {"testFilter": []}])
def test_bad_config_fails(tmp_path, config):
    with pytest.raises(ConfigError):
        load_config(write_project(tmp_path, **config))


def test_run_sets_the_flag_around_the_resets_and_reports_per_line(tmp_path):
    plan, chunks = build_plan(load_config(write_project(tmp_path, exclude=["**/Tests/**"])), "r1")
    flag_seen = []
    agents = {c: FakeAgent(tmp_path, c, flag_seen) for c in ("server", "client")}
    records = run_coverage(plan, chunks, tmp_path, agents)

    assert agents["server"].calls == ["Reset", "Load", "Run ['t']", "Run ['u']", "Reset"]
    assert flag_seen == [True, True, False, False]  # instrumented runs, then clean resets
    assert not (tmp_path / "DribbleSpecCoverage/active.json").exists()
    all_records = records["server"] + records["client"]
    counts = line_counts(plan, all_records)
    assert lcov(plan, counts, {1: "m/Boot.lua", 2: "m/A.lua"}) == (
        "TN:r1\nSF:m/Boot.lua\nDA:1,2\nLF:1\nLH:1\nend_of_record\n"
        "SF:m/A.lua\nDA:1,2\nDA:2,2\nDA:3,2\nLF:3\nLH:3\nend_of_record\n")
    assert summarize(plan, counts, {1}) == (
        "BootstrapServer.lua: 1/1 lines (100.0%)\nShared/A.lua: 3/3 lines (100.0%) (never loaded)\n"
        "Total: 4/4 lines (100.0%); 1 of 2 files never loaded")


def test_files_never_loaded_get_zero_hit_lines(tmp_path):
    plan, _ = build_plan(load_config(write_project(tmp_path)), "r1")
    counts = line_counts(plan, [{"test": "load", "files": [], "lines": []}])
    assert "DA:1,0" in lcov(plan, counts, {1: "a", 2: "b", 3: "c"})


def test_a_failed_load_clears_the_flag_and_resets(tmp_path):
    plan, chunks = build_plan(load_config(write_project(tmp_path, contexts=["server"])), "r1")
    agent = FakeAgent(tmp_path, "server", [])
    agent.load_status = "error: deployed source differs from repo: Shared/A.lua"
    with pytest.raises(AgentError, match="^server: Load: error: deployed source differs"):
        run_coverage(plan, chunks, tmp_path, {"server": agent})
    assert agent.calls == ["Reset", "Load", "Reset"]
    assert not (tmp_path / "DribbleSpecCoverage/active.json").exists()


def test_stale_flag_is_deleted_and_contexts_reset_first(tmp_path):
    (tmp_path / "DribbleSpecCoverage").mkdir()
    (tmp_path / "DribbleSpecCoverage/active.json").write_text("{}")
    agent = FakeAgent(tmp_path, "server", [])
    clear_stale_flag(tmp_path, {"server": agent})
    assert agent.calls == ["Reset"] and not (tmp_path / "DribbleSpecCoverage/active.json").exists()
    clear_stale_flag(tmp_path, {"server": agent})
    assert agent.calls == ["Reset"]


def test_source_file_is_relative_to_the_git_root(tmp_path):
    (tmp_path / ".git").mkdir()
    assert source_file(tmp_path / "Mods" / "A.lua") == "Mods/A.lua"
