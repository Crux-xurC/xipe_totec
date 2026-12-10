# Live verification of C through `dotnet fsi`: C's adapter (Repl.Language.C) with embody.fsx and C's seam
# embody.c.fsx (D-c-adapter). NOT swept into test/run.sh. Needs `dotnet` (the .NET 8 SDK) and `clang` (with
# compiler-rt: ASan's runtime) on PATH, and embody (../embody next to this checkout, or $XIPE_TOTEC_EMBODY_DIR);
# without either every test is excluded. For example:
#
#     nix shell github:NixOS/nixpkgs/<xipe_totec's pin>#dotnet-sdk_8 github:NixOS/nixpkgs/<pin>#clang -c elixir test/live/repl_c_test.exs
#
# Target is a copy of test/fixtures/c_sample/ (two C files, a header, compile_flags.txt).
tools? = System.find_executable("dotnet") != nil and System.find_executable("clang") != nil
ExUnit.start(exclude: if(tools?, do: [], else: [:c]), timeout: 300_000)
unless tools?, do: IO.puts("repl_c_test: no `dotnet` or no `clang` on PATH -- every test excluded")

Code.require_file(Path.expand("../../lib/home.exs", __DIR__))
Code.require_file(Path.expand("../../lib/repl/evaluator.exs", __DIR__))
Code.require_file(Path.expand("../../lib/repl/language/c.exs", __DIR__))

defmodule ReplLiveCTest do
  use ExUnit.Case

  alias XipeTotec.{Book, Core}
  alias XipeTotec.Repl.Evaluator
  alias XipeTotec.Repl.Language.C

  @moduletag :c
  @fixture_dir Path.expand("../fixtures/c_sample", __DIR__)

  setup do
    dir = Path.join(System.tmp_dir!(), "xipe_totec_c_live_#{System.unique_integer([:positive])}")
    File.cp_r!(@fixture_dir, dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  # one pass over `calls`: {id, "module.name", args, signature} or {…, marks}; the results by call id. A row already in
  # `book` keeps its value. `inspect`: a function given the temp dir before it is removed.
  defp run(dir, calls, book \\ Book.new(), inspect \\ fn _ -> :ok end) do
    book =
      Enum.reduce(calls, book, fn call, book ->
        {id, node, args, sig, marks} =
          case call do
            {id, node, args, sig} -> {id, node, args, sig, []}
            {_, _, _, _, _} = c -> c
          end

        [module, name] = String.split(node, ".")
        node_id = "n_#{node}"

        book =
          Core.put_node(book, node_id, %{
            module: module, name: name, anykey: sig, shape: [length(args)], marks: marks, effect: "pure", effect_source: "user"
          })

        if Book.get(book, :calls, id), do: book, else: Core.add_call(book, id, %{node: node_id, args: args})
      end)

    {launch_opts, cleanup, [temp]} = C.launch_opts(dir, nil, ["src/calc.c"])

    try do
      Evaluator.run_pass(book, "pass1",
        cwd: dir,
        call_ids: Enum.map(calls, &elem(&1, 0)),
        launch_opts: launch_opts,
        boot_timeout_ms: 90_000,
        launch_module: XipeTotec.Repl.C.Launch,
        eval_template_module: XipeTotec.Repl.C.EvalTemplate,
        scan_module: XipeTotec.Repl.Eval.Scan.Direct.Fsi,
        field_drip_module: XipeTotec.Repl.Eval.FieldDrip.C
      )
      |> case do
        {:ok, book, results} ->
          inspect.(temp)
          {book, Map.new(results, &{&1.call_id, &1})}

        error ->
          error
      end
    after
      cleanup.()
    end
  end

  @i64 "int64_t (int64_t, int64_t)"

  test "C functions with F# arguments: values by their types, references, C's globals start over each row, compare", %{dir: dir} do
    calls = [
      {"a", "src/calc.add", ["1", "2"], @i64},
      {"t", "src/calc.twice", ["⟦a⟧"], "int64_t (int64_t)"},
      {"n", "src/calc.is_neg", ["-3"], "bool (int)"},
      {"h", "src/calc.half", ["0.1"], "double (double)"},
      {"q", "src/calc.square", ["7"], "long (long)"},
      {"b1", "src/calc.bump", [], "int (void)"},
      {"b2", "src/calc.bump", [], "int (void)"},
      {"s", "src/mem.sum3", ["1", "2", "3"], "int64_t (int64_t, int64_t, int64_t)"}
    ]

    {book, r} =
      run(dir, calls, Book.new(), fn temp ->
        # each row's coverage, written by the seam
        assert File.exists?(Path.join(temp, "rows/a.profraw"))
      end)

    assert {:ok, %{repr: "exact", type: "int64", display: "3L"}} = r["a"].outcome
    assert {:ok, %{display: "6L"}} = r["t"].outcome
    assert {:ok, %{type: "bool", display: "true"}} = r["n"].outcome
    assert {:ok, %{type: "float", display: "0.05"}} = r["h"].outcome
    assert {:ok, %{display: "49L"}} = r["q"].outcome
    assert {:ok, %{display: "1"}} = r["b1"].outcome
    assert {:ok, %{display: "1"}} = r["b2"].outcome
    assert {:ok, %{display: "6L"}} = r["s"].outcome

    # nothing written into the project
    assert File.ls!(dir) |> Enum.sort() == ["compile_flags.txt", "include", "src"]

    {_book, r} = run(dir, calls, book)
    for id <- ~w(a t n h q s), do: assert(r[id].compare == "same", id)
  end

  test "UBSan's report makes its row an error, each row's own (signed overflow too); a signature the seam does not take is not sent; outputs", %{dir: dir} do
    {_book, r} =
      run(dir, [
        {"u1", "src/calc.shift", ["1", "40"], "int (int, int)"},
        {"u2", "src/calc.shift", ["2", "41"], "int (int, int)"},
        {"p", "src/mem.length", [~s|"x"|], "size_t (const char *)"},
        # signed overflow: checked (-fno-wrapv; nixpkgs' clang would make it defined)
        {"ov", "src/calc.add32", ["2147483647", "1"], "int (int, int)"},
        # outputs (embody's protocol 2): the inputs given, the outputs read back
        {"dm", "src/mem.divmod", ["17", "5"], "void (int, int, int *, int *)", ["out:2", "out:3"]},
        {"ok", "src/calc.add", ["2", "2"], @i64}
      ])

    assert {:error, "System.Exception: sanitizer: " <> e1} = r["u1"].outcome
    assert e1 =~ "runtime error: shift exponent 40 is too large"
    assert {:error, "System.Exception: sanitizer: " <> e2} = r["u2"].outcome
    assert e2 =~ "shift exponent 41"
    assert {:error, "the call was not sent: the C type const char * is not taken" <> _} = r["p"].outcome
    assert {:error, "System.Exception: sanitizer: " <> ov} = r["ov"].outcome
    assert ov =~ "signed integer overflow: 2147483647 + 1"
    assert {:ok, %{repr: "exact", type: "(int * int)", display: "(3, 2)"}} = r["dm"].outcome
    assert {:ok, %{display: "4L"}} = r["ok"].outcome
  end

  test "ASan ends the REPL: the row is session_hung at once, the rest aborted", %{dir: dir} do
    {t, {_book, r}} =
      :timer.tc(fn ->
        run(dir, [
          {"a", "src/calc.add", ["1", "2"], @i64},
          {"o", "src/mem.oob", ["4"], "int (int)"},
          {"z", "src/calc.add", ["3", "4"], @i64}
        ])
      end)

    assert {:ok, %{display: "3L"}} = r["a"].outcome
    assert {:error, "session_hung" <> _} = r["o"].outcome
    assert r["z"].outcome == :aborted
    assert t < 60_000_000
  end

  test "an embody whose embody.c.fsx speaks another protocol: the start ends at once, naming it", %{dir: dir} do
    old = Path.join(dir, "old_embody")
    File.mkdir_p!(old)
    real = XipeTotec.Repl.Embody.dir()
    for f <- ~w(embody.fsx embody.c.hooks.c), do: File.cp!(Path.join(real, f), Path.join(old, f))
    File.write!(Path.join(old, "embody.c.fsx"), String.replace(File.read!(Path.join(real, "embody.c.fsx")), "let protocol = 2", "let protocol = 0"))
    before = System.get_env("XIPE_TOTEC_EMBODY_DIR")
    System.put_env("XIPE_TOTEC_EMBODY_DIR", old)

    try do
      assert {:error, {:boot_failed, {:exited_before_ready, "1", reason}}} = run(dir, [{"a", "src/calc.add", ["1", "2"], @i64}])
      assert reason == "embody.c.fsx at #{old}/embody.c.fsx does not speak protocol 2 (EmbodyC.protocol): update embody (git pull) to the one this Xipe Totec was made with"
    after
      if before, do: System.put_env("XIPE_TOTEC_EMBODY_DIR", before), else: System.delete_env("XIPE_TOTEC_EMBODY_DIR")
    end
  end
end
