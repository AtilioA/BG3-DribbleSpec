# dribblespec-mutate

Mutation testing host for DribbleSpec mods.

Setup (from `tools/mutation/`):

    uv sync
    uv pip install -e C:/Users/AAD/Git/llm-skills/.agents/skills/bg3se-console-ops/bg3se-console-mcp

`uv sync` removes the broker again; repeat the second command after it. `list` and the tests do not need the broker.

    uv run dribblespec-mutate list --config <mutation.config.json>   # plan and patch chunks, offline
    uv run dribblespec-mutate run --config <mutation.config.json>    # game running: statuses and summary
    uv run dribblespec-mutate resume <runId>                         # continue a stopped run
    uv run dribblespec-mutate coverage --config <mutation.config.json>  # game running: line coverage, lcov.info
    uv run pytest

`resume` sends `Restore` then `Prepare`, keeps every mutant that has a result, and records the mutant that was running (`current.json`) as a Timeout with `"resume": true`, unless it has a result line for that attempt. A stop inside the baseline (no `excluded.json`) runs the baseline again. Resume stops if the tests changed since the run started.

Config (paths relative to the config file):

    {
      "mod": "Mod Configuration Menu/Mods/BG3MCM",
      "files": ["Shared/Helpers/Validators/*.lua"],
      "testFilter": { "tags": ["validators"] },
      "ignoreCalls": ["MCMPrint"]
    }

`contexts` (optional, default `["server"]`) lists the Lua contexts to run: `"server"`, `"client"`, or both. The server runs first. Each context has its own Prepare, dry run, coverage, checkpoints, recovery and resets, with its data under `DribbleSpecMutation/<runId>/<context>/`. A mutant runs in a later context only if no earlier context killed it. The combined `DribbleSpecMutation/<runId>/results.jsonl` and the summary give the status and its `context`: Killed, Timeout or RuntimeError if any context had it (in that order), Survived if a covering context passed every test, NoCoverage only if no context covers it. List `"client"` only when every test in the filter runs with writes and network sends stubbed deny-by-default: a mutant can reach client-only writes that never run on the server.

`mod` is the `Mods/<Folder>` directory. `files` are globs under `<mod>/ScriptExtender/Lua`. The mod table comes from `<mod>/ScriptExtender/Config.json` (`ModTable`); in game the agent takes the ModuleUUID and the deployed directory from that loaded mod. The tests to run must be owned by that ModuleUUID. `testFilter` (`tags`, `name`) and `ignoreCalls` are optional.

`coverage` uses the same config (`ignoreCalls` has no effect). It installs chunks with a line probe `__M.L(id)` before each statement of installed code and no mutant, then runs each selected test once per context (Prepare, dry run, Restore). Mutation runs use chunks without probes. A line is covered if a passed test hit a statement that starts on it in any context. It writes `DribbleSpecMutation/<runId>/lcov.info` (`TN`, `SF` as the path from the git root, `DA` with the number of passing (context, test) runs, `LF`, `LH`) and prints covered / measured lines per file and in total. Statement lines outside installed code (load-time code, Ignored functions) are "not measured" and have no `DA` record.
