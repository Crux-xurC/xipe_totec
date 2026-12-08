# `lib/repl/language/llvm_ir.exs`

LLVM IR's declaration: extension `ll`, REPL `fsi`, no build tool, scanner `Scanner.LlvmIr` (`lib/scanner/llvm_ir.exs`); the adapter is
C's (`lib/repl/c/launch.exs`, `lib/repl/c/eval_template.exs`, `lib/repl/eval/field_drip/c.exs`, fsi's scan).

**Decisions homed here**: [D-llvm-ir-adapter](#d-llvm-ir-adapter)
**Takes part in**: D-c-adapter ([`lib/repl/language/c.exs`](lib-repl-language-c.exs.md)), D-node-marks ([`lib/identity.exs`](lib-identity.exs.md)),
D-scanners ([`lib/scanner/lsp.exs`](lib-scanner-lsp.exs.md))

<a id="d-llvm-ir-adapter"></a>

## D-llvm-ir-adapter — C ABI functions a tool lowered into LLVM IR, known from the tool's record, called as C's

**Decided** (2026-12-08, crux; checked with clang 21.1.8 and the .NET 8 SDK 8.0.419):

- **What it is for**: Chicomecoatl's derivative turns the regions of C code no calc row passed into functions of their own (LLVM's code
  extractor), so each can be given rows. Its output is a directory: one `.ll` file per C file (the whole module, the region's functions
  made visible) and `lowered.jsonl`, its record of each region. That directory is a project for Xipe Totec
- **The functions come from the record, not the IR** (`Scanner.LlvmIr`): each line `"state": "lowered"` with `lowered_as` is a node of
  `<module>.ll`, `anykey` its C signature (`bool (int, int, int *, int *)`), `shape` the count of its inputs, `marks` `"out:<position>"`
  for its outputs, `span` the region's first line, `body_hash` the original function's. The IR keeps no C types (no signedness; a pointer
  to anything), so what they are is the tool's to say. No links
- **Built and called as C's**: every `.ll` file and embody's hooks into one shared library (the IR already holds UBSan's checks and LLVM's
  coverage; ASan is added by the build), fsi under ASan's runtime, the library loaded afresh for each row; outputs through
  `EmbodyC.callOut` (D-c-adapter). `-Wno-override-module` joins C's flags (the IR names its target)

**Why**: the lowered functions need the same tables as the C side (functions, calc rows, values, UBSan's reports), and C's adapter already
evaluates C ABI functions. A language of its own keeps them apart from a C project's own files: the `.ll` holds the original functions
too, so building it with the C files would define them twice.

**Alternatives**:

- **Lowered functions as part of the C project.** Not chosen: the original functions would be defined twice
- **Reading the functions from the IR** (its `define`s). Not chosen: the C types (signedness, what a pointer points to, which pointers are
  outputs) are not in it
- **Writing C from the IR** (a C back end). Not chosen: not in LLVM, and the region's checks and counters would be lost

## Notes

- Checked (2026-12-08) through the CLI on a work copy: a C project evaluated with `--record`, manuscript `--llvm`, derivative
  `--from-manuscript` (8 regions: 5 functions, 3 within them), then the lowered project scanned (5 nodes) and its rows evaluated:
  `xt_acc_11_31 3 10` = `13`, `4 10` = `9`, `3 2147483647` UBSan's signed overflow, `void (void)` regions `()`
- Tests: `test/llvm_ir_adapter_test.exs`
