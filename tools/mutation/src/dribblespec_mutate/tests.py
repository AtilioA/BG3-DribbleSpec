"""Run the same named test selection through the public DribbleSpec runner."""
import json
from pathlib import Path

from . import ConfigError, load_config
from .run import AgentError, Console, EVAL_DEADLINE_S, lua_list, lua_str


def expression(config):
    selection = config.testFilter
    tags = selection.get("tags", [])
    name = selection.get("name")
    if (set(selection) - {"tags", "name"} or not isinstance(tags, list)
            or not all(isinstance(t, str) for t in tags)
            or (name is not None and not isinstance(name, str))):
        raise ConfigError("testFilter supports only a string name and a list of string tags")
    options = f"tags={lua_list(tags)}, ownerModuleUUID=Mods[{lua_str(config.modTable)}].ModuleUUID"
    if name is not None:
        options += f", namePattern={lua_str(name)}"
    return ("(function() local r = Mods.Dribbles.DribbleSpec.Run({" + options
            + "}); return Ext.Json.Stringify({r.status, r.summary.total, r.summary.failed, r.summary.skipped}) end)()")


def cmd_tests(args):
    config = load_config(Path(args.config), args.group, args.context)
    expr = expression(config)
    try:
        console = Console()
        try:
            failed = False
            for context in config.contexts:
                response = console.loop.run(console.session.eval(context, expr, EVAL_DEADLINE_S))
                if response.outcome != "succeeded":
                    raise AgentError(f"{context}: eval {response.outcome}: {response.error}")
                # decode_result returns the first entry; decode the complete serialized result here.
                raw = response.result or ""
                if len(raw) < 2 or raw[0] != '"' or raw[-1] != '"':
                    raise AgentError(f"{context}: unexpected eval result: {raw}")
                status, total, failures, skipped = json.loads(raw[1:-1])
                print(f"{context}: {status}, {total} tests, {failures} failed, {skipped} skipped")
                failed |= status != "passed" or total == 0
            return int(failed)
        finally:
            console.close()
    except AgentError as e:
        print(f"error: {e}")
        return 1
