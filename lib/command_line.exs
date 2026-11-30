defmodule XipeTotec.CommandLine do
  @moduledoc """
  `xipe do`'s argv → command-list parsing.

      xipe do <method> [key=value...] [-- <method> [key=value...]]...

  Deliberately hand-rolled rather than OptionParser for the `--`-separated
  command groups: OptionParser's own `--` handling is about ending *its*
  option parsing, not a repeatable general-purpose separator, and every
  token after the method name is a plain `key=value` pair, not a `--flag`.

  Value rules (`parse_value/1`), in order:

    * `[...]` -- always a list: `[]` is empty, `[10]` is one element,
      `[1,2]` two. The only way to write a zero- or one-element list
      (`row/add`'s `args` for a 0/1-arity function, `eval`'s `call_ids`
      for a single call).
    * anything else containing a comma -- a list (`args=1,2`)
    * anything else -- the plain string

  A comma that is part of the text, not a separator, is written `\,`
  (escaped). So a string with a comma in it -- a sentence, a reason -- can
  be written: `reason=no I/O\, no randomness` is the one string
  `"no I/O, no randomness"`, where a bare comma would have split it into a
  list. `\,` works inside `[...]` too (`[a\,b]` is the one element `a,b`).
  A backslash before anything but a comma is left as it is.
  """

  @type command :: %{String.t() => term()}

  @doc "`xipe do`'s argv (after the optional `--dir <dir>`) to a command list."
  @spec parse([String.t()]) :: [command()]
  def parse(args), do: args |> groups() |> Enum.map(&parse_command_group/1)

  @doc "argv split on `--` into the command groups (empty groups dropped)."
  @spec groups([String.t()]) :: [[String.t()]]
  def groups(args) do
    args
    |> Enum.chunk_while(
      [],
      fn
        "--", acc -> {:cont, Enum.reverse(acc), []}
        token, acc -> {:cont, [token | acc]}
      end,
      fn acc -> {:cont, Enum.reverse(acc), []} end
    )
    |> Enum.reject(&(&1 == []))
  end

  @spec parse_value(String.t()) :: String.t() | [String.t()]
  def parse_value("[" <> rest = v) do
    case String.split_at(rest, -1) do
      {"", "]"} -> []
      {inner, "]"} -> split_escaped(inner)
      _ -> plain(v)
    end
  end

  def parse_value(v), do: plain(v)

  # A string when no comma separates it (a lone `\,` is one such string), a
  # list when an unescaped comma does.
  defp plain(v) do
    case split_escaped(v) do
      [one] -> one
      many -> many
    end
  end

  # Split on unescaped commas; `\,` becomes a literal comma in its element.
  defp split_escaped(s), do: split_escaped(String.graphemes(s), "", [])
  defp split_escaped(["\\", "," | rest], cur, acc), do: split_escaped(rest, cur <> ",", acc)
  defp split_escaped(["," | rest], cur, acc), do: split_escaped(rest, "", [cur | acc])
  defp split_escaped([c | rest], cur, acc), do: split_escaped(rest, cur <> c, acc)
  defp split_escaped([], cur, acc), do: Enum.reverse([cur | acc])

  defp parse_command_group([method | kvs]), do: %{"method" => method, "params" => Map.new(kvs, &parse_kv/1)}

  defp parse_kv(kv) do
    case String.split(kv, "=", parts: 2) do
      [k, v] -> {k, parse_value(v)}
      [k] -> {k, ""}
    end
  end
end
