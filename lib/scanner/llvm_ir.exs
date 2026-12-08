Code.require_file("../book.exs", __DIR__)
Code.require_file("../scanner.exs", __DIR__)
Code.require_file("c.exs", __DIR__)
Code.require_file("../repl/c/eval_template.exs", __DIR__)

defmodule XipeTotec.Scanner.LlvmIr do
  @moduledoc """
  LLVM IR's scan: the functions a tool lowered, read from its record
  `lowered.jsonl` at the project's root, not from the IR
  ([D-llvm-ir-adapter](../../document/verification/lib-repl-language-llvm_ir.exs.md#d-llvm-ir-adapter)).
  The IR does not keep C's types (an `i32` is `int` or `unsigned`, a `ptr`
  points to anything); the record says what the tool made of them.

  Each line with `"state": "lowered"` and `lowered_as` (a line `within`
  another region has no function of its own) is a node of the file
  `<module>.ll`: `name` the function (`lowered_as`), `anykey` its C
  signature, `shape` its inputs' count, `marks` `"out:<position>"` for its
  outputs, `visibility` `"public"`, `span` the region's first line,
  `body_hash` the line's (the original function's). Lines of another state
  are not nodes. No links.
  """

  @behaviour XipeTotec.Scanner

  alias XipeTotec.Scanner

  @impl Scanner
  def begin(root, _language, _opts) do
    path = Path.join(root, "lowered.jsonl")

    case File.read(path) do
      {:ok, text} ->
        lines = for l <- String.split(text, "\n", trim: true), {:ok, j} <- [JSON.decode(l)], do: j
        {:ok, %{lines: lines}}

      _ ->
        {:error, "no lowered.jsonl at #{root}: the functions of LLVM IR are read from the record of the tool that made them"}
    end
  end

  @impl Scanner
  def describe(_ctx), do: "the lowering tool's record (lowered.jsonl)"

  @impl Scanner
  def finish(_ctx), do: :ok

  @doc "The nodes `begin/3`'s record holds for the `.ll` file `path`."
  @spec defs(map()) :: [map()]
  def defs(%{path: path, ctx: %{lines: lines}}) do
    module = String.replace_suffix(path, ".ll", "")

    for %{"state" => "lowered", "lowered_as" => name, "module" => ^module} = l <- lines do
      outs = l["outputs"] || []
      params = XipeTotec.Repl.C.EvalTemplate.signature(l["signature"], outs)

      %{
        module: module,
        name: name,
        anykey: l["signature"],
        shape: [
          case params do
            {:ok, _, inputs} -> length(inputs)
            _ -> 0
          end
        ],
        marks: Enum.map(outs, &"out:#{&1}"),
        refusal:
          case params do
            {:error, why} -> why
            _ -> nil
          end,
        visibility: "public",
        span: List.first(l["start"] || []),
        body_hash: l["body_hash"]
      }
    end
    |> Enum.uniq_by(& &1.name)
  end

  @impl Scanner
  def scan_defs(book, sheet_id, file), do: Scanner.put_defs(book, sheet_id, defs(file))

  @impl Scanner
  def scan_links_report(book, node_ids, file) do
    own = for d <- defs(file), id = node_ids[{d.module, d.name, d.anykey}], do: id
    {Scanner.put_links(book, [], own), []}
  end
end
