from pathlib import Path

import lupa.lua53 as lupa
import pytest

RUNTIME = (Path(__file__).parents[3] / "DribbleSpec/Mods/DribbleSpec/ScriptExtender/Lua/Shared/DribbleSpec/Coverage/Runtime.lua")


class CoverageLua:
    """A sandboxed Lua 5.3 state with the coverage Runtime at Mods.Dribbles.Coverage.Runtime."""

    def __init__(self):
        self.rt = lupa.LuaRuntime(register_eval=False, register_builtins=False)
        g = self.rt.globals()
        g.io = g.os = g.package = g.require = g.dofile = g.loadfile = None
        self.runtime = self.run(RUNTIME.read_text(encoding="utf-8"), "@Runtime.lua")
        self.rt.execute("Mods = { Dribbles = { Coverage = {} } }")
        g.Mods.Dribbles.Coverage.Runtime = self.runtime

    def compile(self, text: str, name: str = "=chunk"):
        result = self.rt.globals().load(text, name, "t")
        if isinstance(result, tuple):
            raise SyntaxError(result[1])
        return result

    def run(self, text: str, name: str = "=chunk"):
        return self.compile(text, name)()


@pytest.fixture
def lua_factory():
    return CoverageLua
