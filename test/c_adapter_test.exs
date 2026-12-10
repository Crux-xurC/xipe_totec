# C's adapter without clang or dotnet: the template, the signatures the seam takes, the start script, and the
# scanner over clang's JSON written by hand. The live check is test/live/repl_c_test.exs.
ExUnit.start()

Code.require_file(Path.expand("../lib/home.exs", __DIR__))
Code.require_file(Path.expand("../lib/repl/language/c.exs", __DIR__))

defmodule CAdapterTest do
  use ExUnit.Case

  alias XipeTotec.{Book, Scanner}
  alias XipeTotec.Repl.C.{EvalTemplate, Launch}
  alias XipeTotec.Repl.Language.C

  @limits %{timeout: 5000}

  describe "the template" do
    test "three submissions: the seam's call from the node's signature, each argument boxed in parentheses" do
      text = EvalTemplate.build(%{call_id: "r1", module: "src/calc", name: "add", args: ["1", "-2"], anykey: "int64_t (int64_t, int64_t)", limits: @limits})

      assert text == """
             Embody.start "r1" 5000 None;;
             let xt_r1 = Embody.call (fun () -> EmbodyC.call<int64> "r1" xt_c_lib "int64_t (int64_t, int64_t)" "add" [| box (1); box (-2) |]);;
             Embody.finish "r1" "src/calc" "add" 2;;
             """
    end

    test "void and no parameters: unit and an empty array" do
      text = EvalTemplate.build(%{call_id: "v", module: "m", name: "f", args: [], anykey: "void (void)", limits: @limits})
      assert text =~ ~s{EmbodyC.call<unit> "v" xt_c_lib "void (void)" "f" [|  |]}
    end

    test "a signature the seam does not take is not sent: the row fails with why" do
      assert EvalTemplate.build(%{call_id: "p", module: "m", name: "len", args: [~s|"x"|], anykey: "size_t (const char *)", limits: @limits}) ==
               ~s|Embody.fail "p" "the call was not sent: the C type const char * is not taken (integers, float, double, bool, by value)";;\n|
    end

    test "signatures: C's spellings of integers, floating point and bool; pointers, structs and variadics are not taken" do
      assert EvalTemplate.signature("int (int, int)") == {:ok, "int", ["int", "int"]}
      assert EvalTemplate.signature("unsigned long (const long int, unsigned)") == {:ok, "uint64", ["int64", "uint32"]}
      assert EvalTemplate.signature("_Bool (signed char, uint8_t, double, float)") == {:ok, "bool", ["sbyte", "byte", "float", "float32"]}
      assert EvalTemplate.signature("void (void)") == {:ok, "unit", []}
      assert {:error, "the C type int * is not taken" <> _} = EvalTemplate.signature("int (int *)")
      assert {:error, "the C type struct point is not taken" <> _} = EvalTemplate.signature("struct point (int)")
      assert {:error, "a variadic function" <> _} = EvalTemplate.signature("int (int, ...)")
      assert {:error, _} = EvalTemplate.signature(nil)
    end

    test "outputs: the parameters the node's marks name, read back; the value the return and the outputs" do
      sig = "bool (int, int, int *, int *)"
      assert EvalTemplate.signature(sig, [2, 3]) == {:ok, "bool * int * int", ["int", "int"]}
      assert EvalTemplate.signature("void (int, int *)", [1]) == {:ok, "int", ["int"]}
      assert {:error, "the output int is not a pointer"} = EvalTemplate.signature("void (int, int)", [1])
      assert {:error, "no parameter 4 to be an output"} = EvalTemplate.signature(sig, [4])

      text = EvalTemplate.build(%{call_id: "x", module: "m", name: "f.r", args: ["20", "3"], anykey: sig, marks: ["out:3", "out:2"], limits: @limits})
      assert text =~ ~s{EmbodyC.callOut<bool * int * int> "x" xt_c_lib "bool (int, int, int *, int *)" "f.r" [ 2; 3 ] [| box (20); box (3) |]}
    end
  end

  describe "the start" do
    test "embody and clang checked first; one library built once with the sanitizers and coverage; fsi under ASan's runtime" do
      script =
        Launch.start_script(sources: ["/p/src/a.c"], compile_flags: ["-Iinclude"], lib: "/t/lib.so", dir: "/t", log: "/t/build.log", init: "/t/init.fsx")

      assert script =~ "does not speak protocol 2 (EmbodyC.protocol)"
      assert script =~ "'-fno-wrapv'"
      assert script =~ "command -v clang"
      assert script =~ "clang '-O0' '-g' '-fPIC' '-shared' '-fsanitize=address,undefined' '-shared-libasan'"
      assert script =~ "'-Iinclude' -o '/t/lib.so' '/p/src/a.c' "
      assert script =~ "embody.c.hooks.c' > '/t/build.log' 2>&1 || { echo 'the C build failed (clang):'"
      assert script =~ ~s|exec env LD_PRELOAD="$asan" ASAN_OPTIONS=detect_leaks=0:exitcode=86 |
      assert script =~ "dotnet fsi --quiet --use:'/t/init.fsx'"
    end

    test "the init file loads the seam, sets its work dir and binds the library" do
      init = Launch.init_file(log: "/t/build.log", rows: "/t/rows", lib: "/t/lib.so")
      assert init =~ ~r/#load ".*embody\.fsx"\nEmbody\.setup "\/t\/build\.log";;\n#load ".*embody\.c\.fsx"\n/
      assert init =~ ~s|EmbodyC.setup "/t/rows";;\nlet xt_c_lib = "/t/lib.so";;\n|
    end

    test "the C files: hidden directories and build/ left out; compile_flags.txt read" do
      root = Path.join(System.tmp_dir!(), "xipe_totec_c_unit_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(root) end)
      for f <- ~w(a.c src/b.c build/gen.c .cache/x.c src/b.h), do: (File.mkdir_p!(Path.dirname(Path.join(root, f))); File.write!(Path.join(root, f), ""))
      File.write!(Path.join(root, "compile_flags.txt"), "-Iinclude\n\n-DX=1\n")
      assert C.sources(root) == ["a.c", "src/b.c"]
      assert C.compile_flags(root) == ["-Iinclude", "-DX=1"]
    end
  end

  describe "the scanner, over clang's JSON" do
    # src/a.c: `static int h(int x) { return x; }` / `int f(int x) { return h(x) + g(x); }` / `int *p(void) { … }` and a prototype
    @a "static int h(int x) { return x; }\nint f(int x) { return h(x) + g(x); }\nint *p(void) { return 0; }\nint g(int x);\n"
    @b "#include <x.h>\nint g(int x) { return x; }\nstatic void init(void) __attribute__((constructor));\nstatic void init(void) {}\n"

    # a FunctionDecl whose text is `piece` of `source`
    defp fun(source, piece, name, type, opts \\ []) do
      {from, len} = :binary.match(source, piece)
      to = from + len

      %{
        "kind" => "FunctionDecl",
        "name" => name,
        "type" => %{"qualType" => type},
        "loc" => Keyword.get(opts, :loc, %{"offset" => from}),
        "range" => %{"begin" => %{"offset" => from}, "end" => %{"offset" => to - 1, "tokLen" => 1}},
        "inner" => Keyword.get(opts, :inner, [%{"kind" => "CompoundStmt", "inner" => Keyword.get(opts, :body, [])}])
      }
      |> Map.merge(if opts[:static], do: %{"storageClass" => "static"}, else: %{})
    end

    defp call(name), do: %{"kind" => "CallExpr", "inner" => [%{"kind" => "DeclRefExpr", "referencedDecl" => %{"kind" => "FunctionDecl", "name" => name}}]}

    defp ctx do
      a = %{
        "inner" => [
          # a header's declaration: not the file's own
          fun(@a, "int g(int x);", "g", "int (int)", loc: %{"offset" => 3, "includedFrom" => %{"file" => "src/a.c"}}, inner: []),
          fun(@a, "static int h(int x) { return x; }", "h", "int (int)", static: true),
          fun(@a, "int f(int x) { return h(x) + g(x); }", "f", "int (int)", body: [call("h"), call("g")]),
          fun(@a, "int *p(void) { return 0; }", "p", "int *(void)"),
          fun(@a, "int g(int x);", "g", "int (int)", inner: [%{"kind" => "ParmVarDecl"}])
        ]
      }

      b = %{
        "inner" => [
          fun(@b, "int g(int x) { return x; }", "g", "int (int)"),
          fun(@b, "static void init(void) __attribute__((constructor));", "init", "void (void)", static: true, inner: [%{"kind" => "ConstructorAttr"}]),
          fun(@b, "static void init(void) {}", "init", "void (void)", static: true, inner: [%{"kind" => "CompoundStmt"}, %{"kind" => "ConstructorAttr"}])
        ]
      }

      files = %{"src/a.c" => %{defs: Scanner.C.definitions(a, @a)}, "src/b.c" => %{defs: Scanner.C.definitions(b, @b)}}
      %{files: files, collisions: %{}}
    end

    test "definitions: bodies only, the file's own; the signature as anykey; static private; refusals for pointers and constructors" do
      ctx = ctx()
      defs = Scanner.C.defs(%{path: "src/a.c", ctx: ctx})

      assert [
               %{module: "src/a", name: "h", anykey: "int (int)", shape: [1], visibility: "private", span: 1, refusal: nil},
               %{name: "f", visibility: "public", span: 2, calls: ["h", "g"]},
               %{name: "p", shape: [0], refusal: "the C type int * is not taken" <> _}
             ] = defs

      assert [%{module: "src/b", name: "g", span: 2}, %{name: "init", refusal: "a constructor: " <> _}] = Scanner.C.defs(%{path: "src/b.c", ctx: ctx})
    end

    test "links: the file's own function, else another file's public one; a constructor told" do
      ctx = ctx()
      file = fn path -> %{root: "/p", path: path, source: "", ctx: ctx} end

      {book, ids} =
        Enum.reduce(~w(src/a.c src/b.c), {Book.new(), %{}}, fn path, {book, ids} ->
          {book, more} = Scanner.C.scan_defs(book, path, file.(path))
          {book, Map.merge(ids, more)}
        end)

      {book, []} = Scanner.C.scan_links_report(book, ids, file.("src/a.c"))
      {book, [report]} = Scanner.C.scan_links_report(book, ids, file.("src/b.c"))

      links = for {_, l} <- book.links, do: {Book.get(book, :nodes, l.node), Book.get(book, :nodes, l.ref)}
      assert links |> Enum.map(fn {n, r} -> {n.name, r.module, r.name} end) |> Enum.sort() == [{"f", "src/a", "h"}, {"f", "src/b", "g"}]
      assert report == %{module: "src/b", reason: "init is a constructor: the library runs it as it is loaded, before every row"}
    end

    test "a file clang could not read fails the scan with clang's first error" do
      ctx = %{files: %{"x.c" => %{error: "x.c:1:1: error: unknown type name 'foo'"}}, collisions: %{}}
      assert_raise RuntimeError, "x.c:1:1: error: unknown type name 'foo'", fn -> Scanner.C.defs(%{path: "x.c", ctx: ctx}) end
    end
  end
end
