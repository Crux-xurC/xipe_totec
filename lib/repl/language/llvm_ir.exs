Code.require_file("../temp_root.exs", __DIR__)
Code.require_file("../language.exs", __DIR__)
Code.require_file("../c/launch.exs", __DIR__)
Code.require_file("../c/eval_template.exs", __DIR__)
Code.require_file("../eval/scan/direct/fsi.exs", __DIR__)
Code.require_file("../eval/field_drip/c.exs", __DIR__)
Code.require_file("../../scanner/llvm_ir.exs", __DIR__)

defmodule XipeTotec.Repl.Language.LlvmIr do
  @moduledoc """
  LLVM IR's `Repl.Language` self-declaration: the C ABI functions a tool
  lowered into `.ll` files (Chicomecoatl's derivative), evaluated as C's are
  ([D-llvm-ir-adapter](../../../document/verification/lib-repl-language-llvm_ir.exs.md#d-llvm-ir-adapter)).

  The project is a directory of `.ll` files and `lowered.jsonl`, the tool's
  record of what each function is (its C signature, its outputs). Its
  functions come from that record (`Scanner.LlvmIr`), not from the IR. The
  library is built and called as C's (`Repl.C.Launch`, `Repl.C.EvalTemplate`):
  every `.ll` file and embody's hooks into one shared library with ASan (the
  IR already holds UBSan's checks and LLVM's coverage), fsi under ASan's
  runtime, the library loaded afresh for each row; outputs through the
  nodes' `out:<position>` marks.
  """
  @behaviour XipeTotec.Repl.Language

  alias XipeTotec.Repl.C.Launch

  @impl true
  def extensions, do: ["ll"]

  @impl true
  def repl, do: "fsi"

  @impl true
  def build_tools, do: []

  @impl true
  def scanner, do: [XipeTotec.Scanner.LlvmIr]

  @impl true
  def adapter do
    %{
      launch: XipeTotec.Repl.C.Launch,
      eval_template: XipeTotec.Repl.C.EvalTemplate,
      scan: XipeTotec.Repl.Eval.Scan.Direct.Fsi,
      field_drip: XipeTotec.Repl.Eval.FieldDrip.C
    }
  end

  # as C's: the start script, init file, the library, the rows' files and the log in a temp dir
  @impl true
  def launch_opts(root, _build_tool, _files) do
    root = Path.expand(root)
    dir = Path.join(XipeTotec.Repl.TempRoot.dir(), "xipe_totec_c_#{System.unique_integer([:positive])}")
    rows = Path.join(dir, "rows")
    File.mkdir_p!(rows)
    lib = Path.join(dir, "lib.so")
    log = Path.join(dir, "build.log")
    init = Path.join(dir, "init.fsx")
    script = Path.join(dir, "start.sh")
    File.write!(init, Launch.init_file(log: log, rows: rows, lib: lib))

    File.write!(
      script,
      Launch.start_script(
        sources: Enum.map(sources(root), &Path.join(root, &1)),
        compile_flags: [],
        lib: lib,
        dir: dir,
        log: log,
        init: init
      )
    )

    {[script: script], fn -> File.rm_rf!(dir) end, [dir]}
  end

  @doc "The `.ll` files under `root` (relative, sorted), leaving out hidden directories and `build/`."
  @spec sources(String.t()) :: [String.t()]
  def sources(root) do
    root
    |> Path.join("**/*.ll")
    |> Path.wildcard()
    |> Enum.map(&Path.relative_to(&1, root))
    |> Enum.reject(&XipeTotec.Scanner.C.skipped?/1)
    |> Enum.sort()
  end
end
