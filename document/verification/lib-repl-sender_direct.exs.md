# `lib/repl/sender_direct.exs`

The bundled `Repl.Sender`: starts the REPL locally with erlexec in its own process group, forwards its stdout and stderr to the caller as
`{handle, {:data, binary}}`, turns its end into `XT_EXIT <status>`, and writes, interrupts (SIGINT) or kills (SIGKILL) it. The REPL's
executable is looked up on the project environment's `PATH` first. A launch message's `"wrap"` (the project's `eval.wrap`, D-eval-wrap) is
put in front of it.

**Decisions homed here**: [D-sender-contract](#d-sender-contract), [D-repl-scope](#d-repl-scope)
**Files with it**: `lib/repl/scope.exs` (the scope: whether there is one, its name, what is in it, ending it)
**Takes part in**: D-text-repl ([`lib/repl/sender.exs`](lib-repl-sender.exs.md)), D-hang-handling
([`lib/repl/evaluator.exs`](lib-repl-evaluator.exs.md)), D-project-env ([`lib/project_env.exs`](lib-project_env.exs.md)), D-eval-wrap
([`lib/project_config.exs`](lib-project_config.exs.md#d-eval-wrap))

<a id="d-sender-contract"></a>

## D-sender-contract — one message shape, exit as a marker, a process group

**Decided** (2026-09-18, revised 2026-09-22):

- **Push only, one shape**: everything reaches the caller as `{handle, {:data, binary}}`. There is no "give me what is buffered" (a PTY has
  no such operation)
- **The process's end is text in the same stream**: `XT_EXIT <status>\n`, made by the Sender from whatever its transport reports (erlexec's
  `:DOWN`: a bare `:normal` for status 0, `{:exit_status, n}` otherwise, decoded with `:exec.status/1`)
- **`write/2`, `interrupt/1`, `kill/1`** on the same handle. The handle is a GenServer that owns the OS pid; a write to a process already
  gone is `{:error, :noproc}`, a kill of it is `:ok` (the aim is already met)
- **A process group** (`{:group, 0}`) with `:kill_group`: a Ctrl-C on Xipe Totec's own CLI does not hit the REPL. `interrupt/1` and
  `kill/1` signal the REPL's own process (erlexec does not signal the group for a positive OS pid: checked 2026-12-08, the text here said it
  did); when that process ends — killed, or dead by itself — `:kill_group` ends the rest of its group, so a REPL's children (`iex -S mix`'s
  build, a start script's `dotnet build`) do not outlive it. A child that leaves the group (`setsid`, a daemon) is not reached by the group:
  [D-repl-scope](#d-repl-scope)
- **`report_process`** (2026-12-08, D-eval-record): when the launch message asks for it, the caller also gets `{handle, {:spawned,
  %{argv, cwd, env, scope}}}` (what was really started; `argv` without the scope's command, `scope` its unit or `nil`) and, just before
  `XT_EXIT`, `{handle, {:ended, %{status, signal, ended_with}}}` (the signal's name, which `XT_EXIT`'s 128 + n cannot tell from an exit
  code; `ended_with`: the processes the scope still held, ended with the REPL). Without it nothing changes for any reader
- **Starting cannot take the caller down**: a spawn erlexec refuses comes back as `{:error, {:spawn_failed, reason}}`; the exit signal of
  the start link is caught and dropped for the length of the start only
- The environment is passed as binaries (erlexec refuses a flake's empty values and UTF-8 text as charlists); `false` unsets a variable

**Why**: receivers (the parser, the Evaluator) then work the same over any transport; exit, results and readiness need one watcher. A raw
`Port` cannot make a process group or signal one.

**Alternatives**: a separate exit message per transport; `Port.open` with `kill -9` of one pid (left grandchildren orphaned).

**Files**: `lib/repl/sender_direct.exs`, `lib/repl/sender.exs`; tests `test/repl_sender_direct_test.exs` (it caught the `:normal` decoding).


<a id="d-repl-scope"></a>

## D-repl-scope — the REPL in a scope of its own, ended whole

**Decided** (2026-12-08, crux): every REPL is started in a transient systemd scope of the user's instance (`systemd-run --user --scope`,
`lib/repl/scope.exs`), one per session, outermost (around `eval.wrap`'s command too). `kill/1`, and the REPL's end by itself, end the whole
scope (`systemctl --user kill --signal=KILL`) besides the process group. A machine without the scope runs the REPL as before, in its
process group only:

- The scope is used when `systemd-run` and `systemctl` are found and a probe scope starts (`true` in a scope, once per BEAM, remembered)
- `XIPE_TOTEC_SCOPE=off` turns it off
- `--expand-environment=no`: otherwise systemd-run reads `$NAME` and `$$` in the command as its own variables, and an argument would not
  reach the REPL as written (seen: `$$` became `$`)

**Why**:

- A process the REPL starts can leave its process group (`setsid`, a double-forked daemon, a build server started detached). After that,
  nothing in the group tells which process it is, so the group cannot end it. A cgroup holds every process started in it, wherever it
  goes, also one that cleared its environment
- `systemd-run --scope` executes the command in place: the REPL keeps the pid erlexec started, its environment and working directory, and
  its death is seen as before (the signal included). Checked: about 80 ms more to start
- Ended whole also when the REPL dies by itself, as `:kill_group` does for the group: a C library that segfaults should not leave its
  servers behind

**Alternatives**:

- **Finding them by a mark in the environment** (`XIPE_TOTEC_RECORD`, D-eval-record): kept for recorded passes, as the way without a scope.
  Not enough alone: a process that clears its environment loses it
- **Walking parent links**: misses a double-forked daemon, whose parent is gone at once
- **Each adapter turning such servers off** (as F#'s `--disable-build-servers`): one language at a time, and only for what is known
- **Writing to the cgroup's `cgroup.kill`** directly: the same, but the path would be Xipe Totec's to find; `systemctl` already knows it
- **A scope only for recorded passes**: not chosen (crux): every evaluation should leave nothing running

## Notes

- `with_files/2` turns `message["files"]` into `-r <file>` for iex; OCaml's and Haskell's launches do not use `files` for that reason
- Not supervised: a caller that dies without `kill/1` leaves the GenServer and the group behind
- `:kill_group` (2026-12-08): until then `kill/1` ended only the REPL's own process; its children ran on (`sh -c 'sleep 77 & wait'`:
  the `sleep` stayed after `kill/1`), against what this record said. Found while ecdysis (a separate project reading D-eval-record's
  records) checked the same erlexec call. Test: `kill/1 takes the REPL's children with it …`
- The child that leaves the group, a to-do since 2026-12-08, is done the same day: [D-repl-scope](#d-repl-scope)
- Verified: not yet verified cold (written from the code, 2026-10-19)
