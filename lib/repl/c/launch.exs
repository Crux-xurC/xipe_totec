Code.require_file("../embody.exs", __DIR__)
Code.require_file("../fsharp/launch.exs", __DIR__)

defmodule XipeTotec.Repl.C.Launch do
  @moduledoc """
  C's `launch`, on F#'s: F# Interactive (`dotnet fsi --quiet`) with
  `embody.fsx` and C's seam `embody.c.fsx`
  ([D-c-adapter](../../../document/verification/lib-repl-language-c.exs.md#d-c-adapter)).

  The REPL is started as `sh <start script>` (`start_script/1`, written by
  `Repl.Language.C.launch_opts/3` into a temp dir removed after the pass).
  The script first checks embody (`embody.fsx`, `embody.c.fsx` speaking
  protocol 2, `embody.c.hooks.c`) and `clang` on `PATH`; otherwise the
  start ends at once, naming what is missing. The first time, it then
  builds one shared library, `lib.so`, from every C file of the target and
  `embody.c.hooks.c`, with clang:

      -O0 -g -fPIC -shared -fsanitize=address,undefined -shared-libasan
      -fprofile-instr-generate -fcoverage-mapping -fno-wrapv <compile_flags.txt>

  (`-fno-wrapv`: nixpkgs' clang adds `-fwrapv` by its hardening, which makes
  signed overflow defined, so UBSan would not check it.)

  A build that fails ends the start, with the start of clang's messages.
  It then `exec`s `dotnet fsi --quiet --use:<init file>` with ASan's runtime
  preloaded -- `LD_PRELOAD` from the same clang (`-print-file-name`), on
  that line only, so neither `sh` nor clang runs under it -- and

    * `ASAN_OPTIONS=detect_leaks=0:exitcode=86`: no leak report when fsi
      ends; a sanitizer that ends the process ends it with 86 (one number
      for every sanitizer, `@sanitizer_exit`)
    * `UBSAN_OPTIONS=print_stacktrace=1`: UBSan's reports let the call go
      on; the seam reads them back and makes the row an error
    * `LLVM_PROFILE_FILE=/dev/null`: coverage is written per row by the
      seam (`rows/<id>.profraw` in the temp dir), not by the runtime

  The init file loads `embody.fsx` and `embody.c.fsx`, calls
  `EmbodyC.setup "<temp dir>/rows"` and binds `xt_c_lib`. The rest -- the
  ready probe, interrupting, `restart_after_timeout` -- is F#'s
  (`build/1`).
  """

  alias XipeTotec.Repl.FSharp.Launch, as: FSharp

  # `EmbodyC.protocol` in the embody.c.fsx this adapter speaks to
  @protocol 2

  # the exit code of a process a sanitizer ended (ASan's `exitcode`)
  @sanitizer_exit 86

  @flags ~w(-O0 -g -fPIC -shared -fsanitize=address,undefined -shared-libasan -fprofile-instr-generate -fcoverage-mapping
            -fno-wrapv -Wno-unused-command-line-argument -Wno-override-module)

  @doc "The protocol this adapter speaks (`EmbodyC.protocol`)."
  @spec protocol() :: pos_integer()
  def protocol, do: @protocol

  @doc "The exit code a sanitizer ends the REPL with."
  @spec sanitizer_exit() :: pos_integer()
  def sanitizer_exit, do: @sanitizer_exit

  @doc "clang's flags for the library (before the project's `compile_flags.txt`)."
  @spec flags() :: [String.t()]
  def flags, do: @flags

  @doc "F#'s launch message (no scripts to load). `opts`: `:cwd`, `:script`, `:env`."
  @spec build(keyword()) :: %{String.t() => term()}
  def build(opts), do: FSharp.build(Keyword.delete(opts, :loads))

  @doc "The init file: F#'s, then the seam loaded, its work dir set and the library bound to `xt_c_lib`."
  @spec init_file(keyword()) :: String.t()
  def init_file(opts) do
    FSharp.init_file(opts[:log]) <>
      """
      #load #{string(XipeTotec.Repl.Embody.path("embody.c.fsx"))}
      EmbodyC.setup #{string(opts[:rows])};;
      let xt_c_lib = #{string(opts[:lib])};;
      """
  end

  @doc """
  The start script. `opts`: `:root`, `:sources` (absolute paths of the
  C files), `:compile_flags` (the project's own), `:lib` (the library to
  build), `:dir` (the temp dir: `done`), `:log`, `:init`.
  """
  @spec start_script(keyword()) :: String.t()
  def start_script(opts) do
    dir = opts[:dir]
    log = opts[:log]
    fsx = XipeTotec.Repl.Embody.path("embody.fsx")
    cfsx = XipeTotec.Repl.Embody.path("embody.c.fsx")
    hooks = XipeTotec.Repl.Embody.path("embody.c.hooks.c")
    hint = "(clone embody next to Xipe Totec, or set XIPE_TOTEC_EMBODY_DIR)"
    missing = fn file, path -> "[ -f #{sh(path)} ] || { echo #{sh("no #{file} at #{path}: C's functions cannot be evaluated " <> hint)}; exit 1; }" end
    sources = Enum.map_join(opts[:sources], " ", &sh/1)
    flags = Enum.map_join(@flags ++ opts[:compile_flags], " ", &sh/1)

    """
    #{missing.("embody.fsx", fsx)}
    #{missing.("embody.c.fsx", cfsx)}
    #{missing.("embody.c.hooks.c", hooks)}
    grep -qF #{sh("let protocol = #{@protocol}")} #{sh(cfsx)} || { echo #{sh("embody.c.fsx at " <> cfsx <> " does not speak protocol #{@protocol} (EmbodyC.protocol): update embody (git pull) to the one this Xipe Totec was made with")}; exit 1; }
    command -v clang > /dev/null || { echo 'no clang on PATH: C is built by clang (the project environment gives it)'; exit 1; }
    asan=$(clang -print-file-name=libclang_rt.asan-x86_64.so)
    [ -f "$asan" ] || { echo "no ASan runtime from clang ($asan): clang's compiler-rt is needed"; exit 1; }
    if [ ! -f #{sh(Path.join(dir, "done"))} ]; then
      clang #{flags} -o #{sh(opts[:lib])} #{sources} #{sh(hooks)} > #{sh(log)} 2>&1 || { echo 'the C build failed (clang):'; head -c 2000 #{sh(log)}; exit 1; }
      : > #{sh(Path.join(dir, "done"))}
    fi
    exec env LD_PRELOAD="$asan" ASAN_OPTIONS=detect_leaks=0:exitcode=#{@sanitizer_exit} UBSAN_OPTIONS=print_stacktrace=1 LLVM_PROFILE_FILE=/dev/null dotnet fsi --quiet --use:#{sh(opts[:init])}
    """
  end

  defdelegate sh(text), to: FSharp
  defdelegate string(text), to: FSharp
end
