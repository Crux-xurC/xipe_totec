Code.require_file("../temp_root.exs", __DIR__)
Code.require_file("../language.exs", __DIR__)
Code.require_file("../c/launch.exs", __DIR__)
Code.require_file("../c/eval_template.exs", __DIR__)
Code.require_file("../eval/scan/direct/fsi.exs", __DIR__)
Code.require_file("../eval/field_drip/c.exs", __DIR__)
Code.require_file("../../scanner/c.exs", __DIR__)

defmodule XipeTotec.Repl.Language.C do
  @moduledoc """
  C's `Repl.Language` self-declaration: a C function of the C ABI, called
  from F# Interactive (`dotnet fsi`, F#'s window) through C's seam
  `embody.c.fsx` ([D-c-adapter](../../../document/verification/lib-repl-language-c.exs.md#d-c-adapter)).

  Every C file of the project (`sources/1`) and embody's
  `embody.c.hooks.c` are built by clang into one shared library with ASan,
  UBSan and LLVM's coverage, in a temp dir (nothing is written into the
  project); the seam loads it afresh for every row. Flags of the project's
  own (`-I`, `-D` …) are read from `compile_flags.txt` at the root, clang's
  own convention, by the build and the scanner alike. The arguments are F#
  expressions (`1`, `-3`, `0.5`, `true`); the functions taken are those
  whose parameters and return are integers, `float`, `double` or `bool` by
  value (`Repl.C.EvalTemplate.signature/1`).

  A C row can end the REPL (a segfault, ASan): the row is `session_hung` and
  the rest `aborted`, as for any REPL that dies (D-hang-handling); a tool
  that evaluates on after a death reads the evaluation's record
  (D-eval-record).

  There is no build tool: clang and `dotnet` come from the project
  environment's `PATH`.
  """
  @behaviour XipeTotec.Repl.Language

  alias XipeTotec.Repl.C.Launch

  @impl true
  def extensions, do: ["c"]

  @impl true
  def repl, do: "fsi"

  @impl true
  def build_tools, do: []

  @impl true
  def scanner, do: [XipeTotec.Scanner.C]

  @impl true
  def adapter do
    %{
      launch: XipeTotec.Repl.C.Launch,
      eval_template: XipeTotec.Repl.C.EvalTemplate,
      scan: XipeTotec.Repl.Eval.Scan.Direct.Fsi,
      field_drip: XipeTotec.Repl.Eval.FieldDrip.C
    }
  end

  # the start script, init file, the library, the rows' files and the log in a temp dir removed after the pass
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
        compile_flags: compile_flags(root),
        lib: lib,
        dir: dir,
        log: log,
        init: init
      )
    )

    {[script: script], fn -> File.rm_rf!(dir) end, [dir]}
  end

  @doc "The C files under `root` (relative, sorted), leaving out those `Scanner.C.skipped?/1` leaves out."
  @spec sources(String.t()) :: [String.t()]
  def sources(root) do
    root
    |> Path.join("**/*.c")
    |> Path.wildcard()
    |> Enum.map(&Path.relative_to(&1, root))
    |> Enum.reject(&XipeTotec.Scanner.C.skipped?/1)
    |> Enum.sort()
  end

  defdelegate compile_flags(root), to: XipeTotec.Scanner.C
end
