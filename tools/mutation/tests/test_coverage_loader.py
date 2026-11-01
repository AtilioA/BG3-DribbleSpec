"""Coverage Loader.lua in lupa, with fake Include, LoadString and file readers."""

import json
from pathlib import Path

import pytest

from coverage_lua import CoverageLua
from dribblespec_coverage import fnv1a32
from dribblespec_coverage.instrument import instrument

LOADER = (Path(__file__).parents[3] / "DribbleSpec/Mods/DribbleSpec/ScriptExtender/Lua/Shared/DribbleSpec/Coverage/Loader.lua")
MOD = "mod-uuid"
A = "Shared/A.lua"
A_SOURCE = "Value = (Value or 0) + 1\nlocal nested = Ext_Require('Shared/B.lua')\nreturn Value, nested\n"
B_SOURCE = "return Marker\n"


class Game:
    """A Lua state with the Loader installed over a recording fake `Include`."""

    def __init__(self, files: dict[str, str], deployed: dict[str, str]):
        self.lua = CoverageLua()
        self.files = files
        g = self.lua.rt.globals()
        g.deployed = self.lua.rt.table_from(deployed)
        g.files = self.lua.rt.table_from(files)
        self.lua.rt.execute("""
            calls, errors = {}, {}
            -- Fake native Include: records the call and runs the plain source in env (or the globals).
            plain = { ["Shared/A.lua"] = "return 'plain A'", ["Shared/B.lua"] = "return Marker" }
            utils = {
                LoadString = function(text, env) if env == nil then return load(text, "=s", "t") end return load(text, "=s", "t", env) end,
            }
            utils.Include = function(mod, path, env)
                table.insert(calls, { mod = mod, path = path, env = env })
                return load(plain[path], "=p", "t", env or _G)()
            end
        """)

    def install(self):
        loader = self.lua.run(LOADER.read_text(encoding="utf-8"), "@Loader.lua")
        self.state = self.lua.rt.eval("""function(loader, parse) return loader.Install({
            utils = utils,
            readUser = function(path) return files[path] end,
            readData = function(path) return deployed[path] end,
            parse = parse,
            directoryOf = function(mod) if mod == "mod-uuid" then return "Folder" end end,
            logError = function(m) table.insert(errors, m) end,
            traceback = function(m) return tostring(m) end,
        }) end""")(loader, lambda text: self.lua.rt.table_from(json.loads(text), recursive=True))
        return self.state

    def include(self, mod, path, env_name=None):
        return self.lua.rt.eval(f"function(mod, path) return table.pack(utils.Include(mod, path, {env_name or 'nil'})) end")(mod, path)


def _run(sources: dict[str, str], deployed: dict[str, str] | None = None) -> Game:
    plan = {"runId": "r1", "modDirectory": "Folder", "files": []}
    files = {"DribbleSpecCoverage/active.json": json.dumps({"runId": "r1"})}
    first = 1
    for index, (path, source) in enumerate(sources.items(), start=1):
        result = instrument(source.encode(), first_id=first)
        first += len(result.probes)
        plan["files"].append({"index": index, "path": path, "sourceHash": fnv1a32(source.encode())})
        files[f"DribbleSpecCoverage/r1/{index}.lua"] = result.chunk
    files["DribbleSpecCoverage/r1/plan.json"] = json.dumps(plan)
    if deployed is None:
        deployed = {f"Mods/Folder/ScriptExtender/Lua/{p}": s for p, s in sources.items()}
    return Game(files, deployed)


def test_without_the_flag_include_is_unchanged():
    game = Game({}, {})
    game.lua.rt.execute("original = utils.Include")
    assert game.install() is None
    assert game.lua.rt.eval("utils.Include == original")


def test_target_file_runs_its_instrumented_copy_in_the_given_env_and_nested_loads_inherit_it():
    game = _run({A: A_SOURCE, "Shared/B.lua": B_SOURCE})
    state = game.install()
    game.lua.rt.execute("""
        env = setmetatable({ Marker = "env", Ext_Require = function(p) return utils.Include("mod-uuid", p) end },
                           { __index = _G })
        Marker = "globals"
    """)
    result = game.include(MOD, A, "env")
    assert (result[1], result[2]) == (1, "env")
    assert game.lua.rt.eval("env.Value") == 1 and game.lua.rt.eval("Value") is None
    assert sorted(state.loaded.keys()) == [1, 2]
    assert len(game.lua.rt.eval("calls")) == 0
    assert sorted(game.lua.runtime.hits.keys()) == [1, 2, 3, 4]


def test_other_files_and_mods_go_to_the_original_include_with_the_inherited_env():
    game = _run({"Shared/B.lua": B_SOURCE})
    game.install()
    game.lua.rt.execute("""
        env = setmetatable({ Marker = "env", Ext_Require = function(p) return utils.Include("mod-uuid", p) end },
                           { __index = _G })
    """)
    assert game.include("other-mod", "Shared/B.lua")[1] is None  # globals: no Marker
    # A non-target file (A) that requires a target (B) without env: B runs in A's env.
    game.lua.rt.execute("plain['Shared/A.lua'] = \"return Ext_Require('Shared/B.lua')\"")
    assert game.include(MOD, A, "env")[1] == "env"
    calls = game.lua.rt.eval("calls")
    assert [(calls[i].mod, calls[i].path) for i in (1, 2)] == [("other-mod", "Shared/B.lua"), (MOD, A)]


def test_changed_deployed_source_loads_unmeasured_and_is_reported():
    game = _run({"Shared/B.lua": B_SOURCE}, deployed={"Mods/Folder/ScriptExtender/Lua/Shared/B.lua": "return 2\n"})
    state = game.install()
    game.include(MOD, "Shared/B.lua")
    assert list(state.errors.values()) == ["deployed source differs from repo: Shared/B.lua"]
    assert len(game.lua.rt.eval("calls")) == 1 and len(state.loaded) == 0


def test_a_run_error_is_logged_returns_nothing_and_pops_the_env():
    game = _run({A: "error('boom')\n", "Shared/B.lua": B_SOURCE})
    game.install()
    game.lua.rt.execute("env = setmetatable({ Marker = 'env' }, { __index = _G }); Marker = 'globals'")
    assert game.include(MOD, A, "env").n == 0
    assert "Failed to execute script: Folder/Shared/A.lua" in game.lua.rt.eval("errors[1]")
    assert game.include(MOD, "Shared/B.lua")[1] == "globals"


def test_flag_without_plan_logs_and_stays_off():
    game = Game({"DribbleSpecCoverage/active.json": json.dumps({"runId": "gone"})}, {})
    assert game.install() is None
    assert "missing" in game.lua.rt.eval("errors[1]")


@pytest.mark.parametrize("data", [b"a\r\nb", b"\xef\xbb\xbfx"])
def test_lua_hash_matches_host_hash(data):
    lua = CoverageLua()
    loader_text = LOADER.read_text(encoding="utf-8")
    fn = lua.run(loader_text.replace("return Loader\n", "return fnv1a32\n"), "@Loader.lua")
    assert fn(data) == fnv1a32(data)
