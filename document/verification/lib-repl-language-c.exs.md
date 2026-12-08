# `lib/repl/language/c.exs`

C's declaration: extension `c`, REPL `fsi` (F# Interactive, F#'s window) with `embody.fsx` and C's seam `embody.c.fsx`, no build tool,
scanner `Scanner.C`; `launch_opts/3` writes the start script and the init file into a temp dir, where the library and each row's files
go too. The adapter is `lib/repl/c/launch.exs` and `lib/repl/c/eval_template.exs`, both on F#'s (`lib/repl/fsharp/`), with fsi's scan
(`lib/repl/eval/scan/direct/fsi.exs`) and `lib/repl/eval/field_drip/c.exs`; the scanner `lib/scanner/c.exs`.

**Decisions homed here**: [D-c-adapter](#d-c-adapter)
**Takes part in**: D-fsharp-adapter ([`lib/repl/language/fsharp.exs`](lib-repl-language-fsharp.exs.md)), D-anykey-shape and
D-node-marks ([`lib/identity.exs`](lib-identity.exs.md)), D-embody ([`lib/repl/embody.exs`](lib-repl-embody.exs.md)),
D-language-adapter ([`lib/repl/language.exs`](lib-repl-language.exs.md)), D-hang-handling ([`lib/repl/evaluator.exs`](lib-repl-evaluator.exs.md)),
D-eval-record ([`lib/repl/sender_record.exs`](lib-repl-sender_record.exs.md))

<a id="d-c-adapter"></a>

## D-c-adapter — C's functions in F# Interactive, through a seam `embody.c.fsx`, built with the sanitizers

**Decided** (2026-12-08, crux; checked with the .NET 8 SDK 8.0.419 and clang 21.1.8):

- **The window is F#'s.** A C function of the C ABI is called from F# Interactive with `embody.fsx`, through C's seam `embody.c.fsx`:
  `EmbodyC.call<int64> "<id>" xt_c_lib "int64_t (int64_t, int64_t)" "add" [| box (1); box (2) |]`. The three submissions, the time
  limit, `restart_after_timeout`, `check/1` and the launch message are F#'s. The arguments are F# expressions, each converted by the seam
  to its parameter's type (`1` is taken for an `int64_t` or a `double`); the value is the F# value the C value becomes (`int64`, `float`,
  `bool`, `unit` for `void`), so `display`, `repr` and `compare` are F#'s
- **The signature is the node's `anykey`**: clang's spelling of the function's type, typedef names kept (`int64_t (int64_t, int64_t)`),
  as the scanner gives it. Taken: integers, `float`, `double`, `bool` by value, `void` as the return (`Repl.C.EvalTemplate.signature/2`,
  the same table as the seam's). Any other function is a node with a `refusal` (`row/add` refuses it with the reason)
- **Outputs** (2026-12-08, embody's protocol 2): a node marked `"out:<position>"` (D-node-marks) has that parameter, a pointer to a type
  taken, as an output: the call is `EmbodyC.callOut<bool * int * int> … [ 2; 3 ] [| inputs |]`, the value the return and the outputs as an
  F# tuple. It is the shape of the functions LLVM's code extractor makes from a region (Chicomecoatl's derivative: the values leaving the
  region are outputs, a region with several exits returns which one it took); C's own scanner marks none, so a C function with pointer
  parameters stays refused
- **One library a pass, built by clang** from every C file of the project and embody's `embody.c.hooks.c`, in the temp dir, with
  `-fsanitize=address,undefined -shared-libasan -fprofile-instr-generate -fcoverage-mapping -fno-wrapv` and the project's own flags
  from `compile_flags.txt` (clang's own convention; the scanner reads it too). Nothing is written into the project. `-fno-wrapv`
  (2026-12-08): nixpkgs' clang adds `-fwrapv` by its hardening (`strictoverflow`), which makes signed overflow defined, so UBSan did
  not check it (found in Chicomecoatl's checks; a signed overflow is now the row's error)
- **fsi runs under ASan's runtime**, preloaded (`LD_PRELOAD`) from the same clang (`-print-file-name`), on the `exec` of fsi only;
  `ASAN_OPTIONS=detect_leaks=0:exitcode=86` (86 is every sanitizer's exit code: they share one), `LLVM_PROFILE_FILE=/dev/null`
- **The seam loads the library afresh for every row** (`NativeLibrary.Load` … `Free`): UBSan reports a place once a process, and the
  mark lives in the library, so a row hitting a place an earlier row hit is reported too. C's globals start over each row (rows do not
  depend on each other through C's state); the library's constructors run each row
- **A sanitizer's report that lets the call go on (UBSan) makes the row an error** (`crash sanitizer: <file>:<line>:<col>: runtime error:
  …`), read back from the row's report file. **One that ends the process (ASan) ends the REPL**: the row is `session_hung` at once and
  the rest `aborted` (D-hang-handling), the report on the REPL's output (the seam's hooks copy it to standard error). A recorded
  evaluation (D-eval-record) leaves what a tool needs to evaluate on (ecdysis)
- **Each row's coverage** is written to `<temp dir>/rows/<call id>.profraw` (kept with a recorded pass)
- **The scanner is clang's AST** (`clang -fsyntax-only -Xclang -ast-dump=json`, a file at a time): every function the file defines,
  module = its path without `.c`, `static` = `private`; links by clang's resolution (the file's own function, else another file's public
  one). A constructor (`__attribute__((constructor))`) is refused and told in the scan's `link_failures`

**Why**:

- Chicomecoatl gives Lean proofs to functions, and lowers what its proofs cannot cover to C ABI functions; those need the same tables
  (functions, links, calc rows) as the high-level side, and a C row can crash the process that runs it. Building with the sanitizers and
  coverage makes a row's undefined behaviour and its paths part of what Xipe Totec records
- F#'s window is the one that has P/Invoke, a time limit per call and a round trip of values already (D-fsharp-adapter); a C REPL would
  need all of these again
- The signature from clang, not from text: C's types (typedefs, `unsigned long int`) are clang's to resolve, and the B3 scanner of
  Chicomecoatl reads the same spelling

**Alternatives**:

- **A C REPL** (cling, clang-repl). Not chosen: nothing to stop a call at a time limit, no round trip of values, one more system to install
- **Calling through delegates declared per signature** (`DllImport`). Not chosen: a type per signature; the seam builds a `calli` from the
  signature instead
- **One load of the library for the whole pass.** Not chosen: UBSan would report a place only for the first row that reaches it (checked)
- **A sanitizer exit code per sanitizer.** Not possible: `exitcode` is a flag common to every sanitizer of the runtime; the kind is in the
  report
- **Detecting constructors by `.init_array`.** Not chosen: the instrumentation adds constructors of its own to every library

**Files**: `lib/repl/language/c.exs`, `lib/repl/c/launch.exs`, `lib/repl/c/eval_template.exs`, `lib/repl/eval/field_drip/c.exs`,
`lib/scanner/c.exs`; embody's `embody.c.fsx` and `embody.c.hooks.c`

## The REPL checked (extending.md §2.2)

| Item | C (through F# Interactive) |
|---|---|
| Start | `dotnet fsi --quiet` under ASan's preloaded runtime; the library built first (about 1 s for the fixture) |
| Loading | the library is loaded by the seam for each row; its constructors run then (none of the project's code runs at the start) |
| Evaluation and display | F#'s, of the F# value the C value becomes (`3L`, `true`, `0.05`, `()`) |
| Failure | a signature the seam does not take is not sent; UBSan's report is the row's error; a segfault or ASan ends the REPL (`session_hung`) |
| Time limit | F#'s; C code cannot be stopped from .NET, so a C loop is a `timeout` and the session is restarted (`restart_after_timeout`) |
| SIGINT | F#'s |

## Notes

- Checked (2026-12-08) on `test/fixtures/c_sample/`, through the CLI on a work copy, `eval --record`: `add` `3L`; `shift 1 40` an error
  with UBSan's line; `length` (a `const char *`) refused by `row/add`; `oob` ended the REPL (`session_hung`), the next row `aborted`;
  ecdysis, given the record, had ASan's `ERROR: AddressSanitizer: heap-buffer-overflow` in `died.output` and evaluated the aborted row
  (`twice 5` = `10L`)
- Linux x86-64 only (ASan's runtime name, cdecl)
- Tests: `test/c_adapter_test.exs` (the template, signatures, the start script, the scanner over hand-written JSON),
  `test/live/repl_c_test.exs` (values, references, globals starting over, compare; UBSan per row, signed overflow; outputs; ASan's death; an `embody.c.fsx` of
  another protocol)
