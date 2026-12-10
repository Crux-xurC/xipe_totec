# `lib/home.exs`

Where Xipe Totec keeps what it writes (`XipeTotec.Home`): the project registry, the selection, the running session's record, the lines
said and `info.json` as `xipe refresh` writes it. Every default path of `Workspace`, `ProjectRegistry`, `Session`, `LogBuffer`, `Info` and
`Dispatch`'s `project/list` comes from here. Also `xipe migrate` (`migrate/2`).

**Decisions homed here**: [D-state-place](#d-state-place)
**Takes part in**: D-workspace ([`lib/workspace.exs`](lib-workspace.exs.md)), D-session-record ([`lib/session.exs`](lib-session.exs.md)),
D-log-buffer ([`lib/log_buffer.exs`](lib-log_buffer.exs.md)), D-surface-table ([`lib/surface_table.exs`](lib-surface_table.exs.md))

<a id="d-state-place"></a>

## D-state-place — what Xipe Totec writes is outside its own directory

**Decided** (crux: the course 2026-12-01, the places 2026-12-10). Xipe Totec writes nothing into its own directory, so that it can run from
a read-only place (a Nix store path, through mict). Before, everything was in the checkout's `tables/` and `info.json` beside `main.exs`.

| What | Where |
|---|---|
| The project registry: `<id>_<name>/project.json`, `table`, `book.jsonl`, `env.json`, `passes/` | `$XDG_DATA_HOME/xipe_totec/project/` (`~/.local/share/…`) — data a person keeps |
| `selection.json` (the chosen project) | `$XDG_STATE_HOME/xipe_totec/` (`~/.local/state/…`) |
| `session.json` (the running `xipe start`) | the same |
| `logging_buffer.txt` (the lines said) | the same |
| `info.json` as `xipe refresh` writes it | the same; read from there, else the one shipped beside `main.exs` (in git, made by `xipe refresh`) |
| Read only, shipped: `defaults.json`, `pipelines.json`, `project_env.json` | beside `main.exs`, as before |

- **`XIPE_TOTEC_STATE_DIR=<dir>` puts everything in one directory** (`<dir>/project/`, `<dir>/selection.json` …): the tests
  (`test/run.sh` makes one for the suite), tezcatl's E2E stack, and several installations side by side. Not `XIPE_TOTEC_HOME`: the
  build without Nix uses that name for where it is installed
- **The selection is no longer derived from the registry's place**: `selection.json` is in the state directory for the default registry;
  a registry passed in (a test's own) keeps its selection beside it (`Home.selection/1`)
- **The old place, until it is moved**: while the new place has no registry and the checkout's `tables/project/` exists, the old place
  is used as it was (`info.json` written beside `main.exs` too) and every command says so on stderr. **`xipe migrate`** moves
  `tables/project/`, `selection.json` and `logging_buffer.txt` once (a rename; a copy and a removal across file systems); refused when
  the new place already has a registry or a `xipe start` is running. Without a step of the person's, nothing is moved: the data is
  theirs
- The Elixir that runs Xipe Totec comes with a package; the one a project's REPL uses is the project's own, from the person's `PATH`
  — a package must not put its Elixir first on the `PATH` it hands to the REPLs

**The package** (`nix build`, `packages.default`: `bin/xipe`, 2026-12-10): the tracked files under `share/xipe_totec/` in the store.
embody is not in it (`XIPE_TOTEC_EMBODY_DIR`). Checked from the store with a bare `PATH`: `choice project`, `scan`, `do`, `eval` on a
copy of the fixture, its state in `XIPE_TOTEC_STATE_DIR`; a row of the target returning `System.get_env("PATH")` gave the `PATH` given
(after its own Elixir's prefix), and `ERL_LIBS` unset.

**Only the Nix build does this** (the 2026-12-02 rule: a difference the Nix and the Nix-free version do not share is written down):

- The Hex packages (cowboy, gun, erlexec …) are given as `-pa` (one per `ebin` directory), not as `ERL_LIBS` as the dev shell does: a
  project's REPL would inherit `ERL_LIBS` and see them
- `bin/xipe` keeps the `PATH` it was given in `XIPE_TOTEC_USER_PATH` and `main.exs` puts it back first thing: `elixir`'s and `erl`'s
  start scripts put the package's Erlang in front, and a REPL would then start with the package's Elixir rather than the project's
- A REPL is started under systemd (`systemd-run --user`), which needs `XDG_RUNTIME_DIR` (a login has it)

**Not chosen**: a writable copy of Xipe Totec to run from (the course of 2026-12-01); moving `tables/` without being asked, at the first
start (a person's data moved by surprise; and two places at once if the move is cut); everything under `$XDG_DATA_HOME` (the session and
the lines said are state, not data to keep).

**Open**: whether a person's copy of `defaults.json`, `pipelines.json` or `project_env.json` under `$XDG_CONFIG_HOME/xipe_totec/` is read
(tezcatl's D-read-only-place does so for its settings).

**Files**: `lib/home.exs`, `lib/workspace.exs`, `lib/project_registry.exs`, `lib/session.exs`, `lib/log_buffer.exs`, `lib/info.exs`,
`lib/dispatch.exs`, `main.exs` (`migrate`, the old place's line), `lib/help.exs`, `test/home_test.exs`, `test/run.sh`.
