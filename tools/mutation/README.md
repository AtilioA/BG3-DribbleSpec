# dribblespec-mutate

Mutation testing host for DribbleSpec mods.

Setup (from `tools/mutation/`):

    uv sync
    uv pip install -e C:/Users/AAD/Git/llm-skills/.agents/skills/bg3se-console-ops/bg3se-console-mcp

`uv sync` removes the broker again; repeat the second command after it. `list` and the tests do not need the broker.

    uv run dribblespec-mutate list --config <mutation.config.json>   # plan and patch chunks, offline
    uv run dribblespec-mutate run --config <mutation.config.json>    # game running: statuses and summary
    uv run dribblespec-mutate resume <runId>                         # continue a stopped run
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

## dribblespec-coverage

Line coverage of a mod's whole DribbleSpec suite, separate from mutation testing (own command, config, game module `Mods.Dribbles.Coverage`, and data folder).

    uv run dribblespec-coverage run --config <coverage.config.json>   # game running

Config (paths relative to the config file):

    {
      "mod": "Mod Configuration Menu/Mods/BG3MCM",
      "include": ["**/*.lua"],
      "exclude": ["**/DribbleSpec/**", "Lib/**"],
      "testFilter": { "tags": ["store"] },
      "contexts": ["server", "client"]
    }

`include` defaults to `["**/*.lua"]`, `exclude` to none, `testFilter` to every test the mod owns, `contexts` to both. Globs are under `<mod>/ScriptExtender/Lua`.

The host writes a copy of each file with a probe `__C.L(id)` before every statement (line numbers unchanged) to `DribbleSpecCoverage/<runId>/` under the SE user folder, and the flag `DribbleSpecCoverage/active.json`. Per context it resets Lua: DribbleSpec loads before the mod and, with the flag set, replaces the global `Ext.Utils.Include`, so `Ext.Require` and the bootstrap load the probed copies (top-level code included). `Load` reports the lines that ran at load (test name `load`) and refuses files whose deployed source differs from the repo. `Run` runs each test alone, in batches under the eval deadline; failed tests count too. The host then deletes the flag and resets each context again. A flag left by a stopped run is deleted (and the contexts reset) at the start of the next `dribblespec-coverage run` or `dribblespec-mutate run`/`resume`.

Output: `DribbleSpecCoverage/<runId>/lcov.info` (`TN`, `SF` as the path from the git root, `DA` with the number of load/test runs over all contexts that ran the line, `LF`, `LH`) and a summary of covered / measured lines per file and in total. Files that never loaded get `DA` lines with 0 hits and are marked "never loaded".
