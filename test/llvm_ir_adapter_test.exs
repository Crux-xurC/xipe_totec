# LLVM IR's adapter without clang or dotnet: the nodes from the lowering tool's record, the `.ll` files, the
# calls they make (outputs). The evaluation itself is C's (test/live/repl_c_test.exs).
ExUnit.start()

Code.require_file(Path.expand("../lib/home.exs", __DIR__))
Code.require_file(Path.expand("../lib/repl/language/llvm_ir.exs", __DIR__))

defmodule LlvmIrAdapterTest do
  use ExUnit.Case

  alias XipeTotec.{Book, Scanner}
  alias XipeTotec.Repl.C.EvalTemplate
  alias XipeTotec.Repl.Language.LlvmIr

  @record [
    ~s|{"region":"src/t.c#168","source":"src/t.c","function":"acc","start":[11,31],"end":[16,4],"body_hash":"h2","layer":"llvm_ir","state":"lowered","module":"src/t","lowered_as":"xt_acc_11_31","signature":"void (int, int, int *)","params":["i","s","s"],"outputs":[2],"exits":[],"whole_function":false}|,
    ~s|{"region":"src/t.c#196","source":"src/t.c","function":"acc","start":[13,7],"end":[13,13],"body_hash":"h2","layer":"llvm_ir","state":"lowered","within":"src/t.c#168"}|,
    ~s|{"region":"src/t.c#0","source":"src/t.c","function":"clamp","start":[1,34],"end":[7,2],"body_hash":"h1","layer":"llvm_ir","state":"lowered","module":"src/t","lowered_as":"clamp","signature":"int (int, int, int)","params":["lo","hi","x"],"outputs":[],"exits":[],"whole_function":true}|,
    ~s|{"region":"src/two.c#60","source":"src/two.c","function":"two","start":[3,14],"end":[8,4],"body_hash":"h3","layer":"llvm_ir","state":"lowered","module":"src/two","lowered_as":"xt_two_3_14","signature":"bool (int, int, int *, int *)","params":["a","b","",""],"outputs":[2,3],"exits":[],"whole_function":false}|,
    ~s|{"region":"src/two.c#9","source":"src/two.c","function":"x","start":[1,1],"end":[1,2],"body_hash":"h4","layer":"llvm_ir","state":"stopped","stop_reason":"unextractable","detail":"no function x in the IR"}|
  ]

  setup do
    root = Path.join(System.tmp_dir!(), "xipe_totec_ll_unit_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)
    for f <- ~w(src/t.ll src/two.ll .cache/x.ll), do: (File.mkdir_p!(Path.dirname(Path.join(root, f))); File.write!(Path.join(root, f), ""))
    File.write!(Path.join(root, "lowered.jsonl"), Enum.join(@record, "\n") <> "\n")
    {:ok, root: root}
  end

  test "the .ll files of the project", %{root: root} do
    assert LlvmIr.sources(root) == ["src/t.ll", "src/two.ll"]
  end

  test "nodes from the record: lowered functions only; the signature as anykey; outputs as marks; the inputs' count as shape", %{root: root} do
    {:ok, ctx} = Scanner.LlvmIr.begin(root, "llvm_ir", [])

    assert [
             %{module: "src/t", name: "xt_acc_11_31", anykey: "void (int, int, int *)", shape: [2], marks: ["out:2"], refusal: nil, span: 11, body_hash: "h2"},
             %{name: "clamp", shape: [3], marks: []}
           ] = Scanner.LlvmIr.defs(%{path: "src/t.ll", ctx: ctx})

    assert [%{name: "xt_two_3_14", shape: [2], marks: ["out:2", "out:3"]}] = Scanner.LlvmIr.defs(%{path: "src/two.ll", ctx: ctx})

    {book, ids} = Scanner.LlvmIr.scan_defs(Book.new(), "s1", %{root: root, path: "src/t.ll", source: "", ctx: ctx})
    assert map_size(ids) == 2
    assert {_book, []} = Scanner.LlvmIr.scan_links_report(book, ids, %{root: root, path: "src/t.ll", source: "", ctx: ctx})
  end

  test "a project without the record cannot be scanned" do
    assert {:error, "no lowered.jsonl at /nowhere" <> _} = Scanner.LlvmIr.begin("/nowhere", "llvm_ir", [])
  end

  test "the call is C's, with the outputs read back" do
    text =
      EvalTemplate.build(%{
        call_id: "r", module: "src/two", name: "xt_two_3_14", args: ["20", "3"], anykey: "bool (int, int, int *, int *)",
        marks: ["out:2", "out:3"], limits: %{timeout: 5000}
      })

    assert text =~ ~s{EmbodyC.callOut<bool * int * int> "r" xt_c_lib "bool (int, int, int *, int *)" "xt_two_3_14" [ 2; 3 ] [| box (20); box (3) |]}
  end
end
