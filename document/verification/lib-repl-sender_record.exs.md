# `lib/repl/sender_record.exs`

A `Repl.Sender` put in front of the one in use (`Sender.Direct`) when an evaluation is asked with `record`. It passes everything on
unchanged and writes down, as it happens, what the REPL was started with, what was written to it, what it printed and how it ended.
`Runner` adds what was planned before the pass and what Xipe Totec made of each row after it.

**Decisions homed here**: [D-eval-record](#d-eval-record)
**Takes part in**: D-sender-contract ([`lib/repl/sender_direct.exs`](lib-repl-sender_direct.exs.md): `report_process`), D-hang-handling
**Files with it**: `lib/records.exs` (where records are, listing them, taking them away), `lib/repl/temp_root.exs` (where a recorded pass
makes its temporary directories), `lib/runner.exs` (`record`, the `pass`/`entry`/`result` lines), `Repl.Evaluator.planned_entries/3`

<a id="d-eval-record"></a>

## D-eval-record — a recorded evaluation keeps what it left, for a tool to read, until the person takes it away

**Decided** (2026-12-08, crux; revised the same day, below): `eval` takes the flag `record`. It is reachable from the CLI and the window
(`--record`), from `xipe do` (`record=true`) and from MCP's `evaluate` (`record: true`). Every pass of that evaluation (one per language,
D-languages-per-pass) keeps three things:

- **Its record**: `<records>/<pass id>_<language>.jsonl`, in the format below. The record's id is the file's name without `.jsonl`
- **The temporary directories its REPL was started from**: scripts-mode's copies, a build, a start script, an init file. They are made in
  the record's work directory `<records>/<record id>.work/` (`Repl.TempRoot`) and kept instead of removed after the pass, so the record's
  `launch` can be started again. The `pass` line names them (`kept`)
- **What its REPL left running**: in a scope (D-repl-scope) nothing is left — the `exit` line names what the scope still held
  (`ended_with`), ended with the REPL. For a machine without the scope, and for a tool that starts the `launch` again outside one, the
  REPL is also started with `XIPE_TOTEC_RECORD=<record id>` in its environment. Every process it starts inherits that mark, also one that
  leaves its process group (`setsid`, a daemon), which `:kill_group` does not reach. After each session ends, the processes still running
  with the mark are written as a `left` line

`<records>` is Xipe Totec's choice, not the person's: `$XDG_RUNTIME_DIR/xipe_totec_records`, else `/tmp/xipe_totec_records`, or
`XIPE_TOTEC_RECORDS_DIR`. Both places are cleared by a reboot. Two methods work on it, so neither needs a directory:

- `record/list`: every record, each with
  - its results by outcome
  - the sessions that ended by themselves: an `exit` before any `kill` or `interrupt`, which is how a REPL that died looks
  - the kept directories and their size
  - the processes with its mark running now
- `record/discard` (`ids=[…]` or `all=true`): takes away, for each record:
  - the processes with its mark. Each one's mark is read again just before it is killed, so a pid reused by another process is left alone
  - its kept directories. Only directories named `xipe_totec_…`, so a record edited by hand cannot make it remove anything else
  - its work directory and its file

What is promised around this:

- **Nothing changes in the evaluation**: the same REPL, the same text written, the same results in the Book. Without `record` nothing is
  written, kept or marked
- **Written as it happens**: each line is written when it happens, so a REPL that dies leaves everything up to its end. For example, a
  segfault in C code called through F#'s P/Invoke ends the whole `dotnet fsi`. Rows after the death are `aborted` (D-hang-handling) and
  never written to the REPL; the record still has them, from the plan (`entry`)
- **Disposable**: nothing Xipe Totec does reads a record. The person lists and discards them

**Why**:

- A REPL that dies leaves no trace in the Book. The row is `session_hung`, as a hang (D-hang-handling: at once since 2026-12-08, at
  the deadline before), with no word of the signal or of what it printed. The rest of the pass is `aborted`, which is not written
- A tool that evaluates again with deaths in mind needs what Xipe Totec knew: how the REPL was started (and the files it was started
  from), the code of every row, and what happened. ecdysis is such a tool, a separate project. It starts the REPL again after a death,
  goes on with the rows left, and writes rows in the Book's shape. With this record, it needs nothing of Xipe Totec but this format and the
  markers (D-markers), and can be tested with records written by hand
- What a recorded pass leaves has one life — kept while it is looked into, taken away together. So the record, the kept directories and
  the marked processes are one option with one way to take them away (crux)

**Alternatives**:

- **The person names the directory** (`record=<dir>`; the first form, 2026-12-08). Withdrawn the same day: listing and discarding would
  need the directory every time
- **The temporary directories kept where they are** (the system temp, `TMPDIR`). Withdrawn: under `nix develop`, `TMPDIR` is a
  directory of that shell and goes with it — for the CLI, after every command. It was checked: the kept directory was gone, and ecdysis
  could not start the REPL. The default place of the records moved off `TMPDIR` for the same reason
- **Copying the temporary directories into the record and rewriting the paths**. Not chosen: paths are also inside files (F#'s start
  script)
- **Finding the REPL's processes by walking parent links while it runs**. Not chosen: it misses a double-forked daemon, whose parent is
  gone at once
- **A cgroup per session for recorded passes only**: a to-do at first; done the same day for every REPL instead (D-repl-scope), with the
  mark kept for where there is no scope
- **Changing the evaluation itself to start a new session after a death**, as after a timeout (D-restart-after-timeout). Not chosen:
  the evaluation stays as it is, and what to do with a death is left to the tool
- **A tool driving Xipe Totec's modules directly**. Not chosen: it would be bound to their internals
- **A recorder put in front of the REPL through `eval.wrap`** (D-eval-wrap). Not chosen: it is a project's setting, not a choice for one
  evaluation, and it cannot see the rows that were never written

## The format (version 1)

JSON Lines, one object a line, in the order things happened. Every line has `type` and `t` (milliseconds since the pass started).

| `type` | When | Fields |
|---|---|---|
| `pass` | first | `format` (`1`), `pass` (the pass id), `language` (Xipe Totec's name for it: `fsharp`, `ocaml` …), `project` (the target's root), `kept` (the temporary directories kept for `launch`), `started_at` (ISO 8601) |
| `entry` | before the REPL starts, one per row planned, in order | `call` (the row's id), `code` (the text to be written to the REPL for it), `refs` (the rows of the same pass it refers to, as the session variables `xt_<id>`), `timeout_ms` (the row's time limit, which its code enforces itself) |
| `launch` | when a session starts (again after a restart: `session` 2, 3 …) | `session` (1, 2 …), `argv` (as started: `eval.wrap`'s command and the files included; not the scope's command), `scope` (the systemd unit it ran in, or `null`), `cwd`, `env` (with `XIPE_TOTEC_RECORD`), `message` (the launch message as the adapter built it: `ready_probe`, `ready_pattern`, `exit_input`, `interruptible`, `restart_after_timeout` …) |
| `send` | each write to the REPL | `session`, `text` |
| `output` | each piece of output (standard output and error together, as Xipe Totec reads them, D-text-repl) | `session`, `text` |
| `exit` | the REPL ended | `session`, `status` (the exit code; for a signal 128 + its number, as `XT_EXIT`), `signal` (its name, `SIGSEGV` …, when a signal ended it; else `null`), `ended_with` (each `pid`, `args`: what the scope still held, ended with the REPL; `[]` without a scope) |
| `interrupt`, `kill` | Xipe Totec interrupted or killed the session (a hang, a timeout's restart, a cancel) | `session` |
| `left` | after a session ended | `session`, `processes` (each `pid`, `args`, `pgid`, `sid`: running with the mark; `[]` for none) |
| `result` | after the pass, one per row | `call`, `outcome` (`ok`, `error`, `timeout`, `max_heap`, `skipped`, `aborted`), `session_gen`; for `ok` the row's fields under the Book's names (`result`, `result_type`, `repr`, `compare`, `bin`: not `type`, which names the line); for `error` `error` (the text the Book gets); for `skipped` `ref` |
| `cancelled` | the evaluation was stopped (`eval/cancel`); no `result` lines then | — |
| `failed` | the pass did not run (its REPL did not start …); no `result` lines then | `reason` |
| `end` | last | — |

- A file without `end` was cut short (Xipe Totec itself stopped)
- `code` is the planned text. After a timeout's restart the rows' references become values (D-restart-after-timeout), so what was
  written may differ: `send` has what was written
- A row Core left out before the pass (a reference that cannot be passed, D-reference-values) has no `entry`, only a `result` `skipped`
- A new field or line type may be added in the same version; a reader ignores what it does not know. A change in meaning is a new `format`
- Sessions of one pass share one mark, so a process left by session 1 is in session 2's `left` line too

## Notes

- Checked (2026-12-08, an Elixir function that leaves `setsid sleep` running and then ends its REPL's BEAM with SIGSEGV, in a work copy
  of Xipe Totec, the CLI under `nix develop -c`):
  - The record had the `exit` (`SIGSEGV`, 139) at 0.8 s, while Xipe Totec waited until 7.8 s and then interrupted and killed
  - `record/list` showed the death, the kept directory and the `sleep`
  - ecdysis, given the record, evaluated the three rows the death left, a reference included
  - `record/discard` ended the `sleep` and removed the directories and the file
- A REPL that echoes continuation prompts (iex: `...(7)> ` for every line of a row's code) makes long `output` lines: four rows were
  398 lines, 76 KB
- Without a scope (D-repl-scope), a process that clears its environment (`env -i`) loses the mark and is not found (checked); it is ended
  by hand (`pkill`)
- Checked again in a scope (2026-12-08, the same function): the `exit` line had `ended_with` `sleep 5555.5`, the `left` line nothing, and
  nothing was running after the pass
- The processes are read from `/proc`: Linux only
- Tests: `test/records_test.exs` (listing, discarding, the work directory), `test/runner_test.exs` (a recorded `eval`: the lines, the mark,
  a place that cannot be written), `test/repl_sender_direct_test.exs` (`report_process`)
