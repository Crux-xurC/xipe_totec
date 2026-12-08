Code.require_file("../fsharp/eval_template.exs", __DIR__)

defmodule XipeTotec.Repl.C.EvalTemplate do
  @moduledoc """
  C's `eval_template`, on F#'s (F# Interactive is the window, C's seam
  `embody.c.fsx` makes the call): the same three fsi submissions per
  entry,

      Embody.start "<id>" <timeout ms> <basis>;;
      let xt_<id> = Embody.call (fun () -> EmbodyC.call<int64> "<id>" xt_c_lib "int64_t (int64_t, int64_t)" "add" [| box (1); box (2) |]);;
      Embody.finish "<id>" "src/calc" "add" 2;;

  The signature is the node's `anykey`, clang's spelling of the function's
  type (`Scanner.C`); `xt_c_lib` is the library the start script built
  (bound in the init file). The arguments are F# expressions, each in
  parentheses; the seam converts each to its parameter's type, so `1` is
  taken for an `int64_t` or a `double`. A signature the seam does not take
  (`fsharp_type/1`: pointers, structs, arrays) is not sent
  ([D-c-adapter](../../../document/verification/lib-repl-language-c.exs.md#d-c-adapter)).
  """

  alias XipeTotec.Repl.FSharp.EvalTemplate, as: FSharp
  alias XipeTotec.Repl.FSharp.Launch

  # C's types taken by value -> the F# type they are seen as (embody.c.fsx's table: keep the two the same)
  @types %{
    "int8_t" => "sbyte", "signed char" => "sbyte", "char" => "sbyte",
    "uint8_t" => "byte", "unsigned char" => "byte",
    "int16_t" => "int16", "short" => "int16",
    "uint16_t" => "uint16", "unsigned short" => "uint16",
    "int32_t" => "int", "int" => "int",
    "uint32_t" => "uint32", "unsigned int" => "uint32",
    "int64_t" => "int64", "long" => "int64", "long long" => "int64", "ssize_t" => "int64", "ptrdiff_t" => "int64",
    "intptr_t" => "int64",
    "uint64_t" => "uint64", "unsigned long" => "uint64", "unsigned long long" => "uint64", "size_t" => "uint64",
    "uintptr_t" => "uint64",
    "float" => "float32", "double" => "float",
    "bool" => "bool", "_Bool" => "bool"
  }

  @spec build(map()) :: String.t()
  def build(entry) do
    case signature(Map.get(entry, :anykey)) do
      {:ok, _, _} -> FSharp.build(entry, &call_expression/1)
      {:error, reason} -> "Embody.fail #{Launch.string(entry.call_id)} #{Launch.string("the call was not sent: " <> reason)};;\n"
    end
  end

  @doc "The call as fsi compiles it: `EmbodyC.call<T> \"<id>\" xt_c_lib \"<signature>\" \"<name>\" [| box (a); … |]`."
  @spec call_expression(map()) :: String.t()
  def call_expression(%{call_id: id, name: name, args: args} = entry) do
    {:ok, ret, _} = signature(Map.get(entry, :anykey))
    boxed = Enum.map_join(args, "; ", &"box (#{&1})")

    "EmbodyC.call<#{ret}> #{Launch.string(id)} xt_c_lib #{Launch.string(entry.anykey)} #{Launch.string(name)} [| #{boxed} |]"
  end

  @doc """
  A function type as clang spells it (`int64_t (int64_t, int64_t)`): the
  F# type of its return (`unit` for `void`) and of its parameters, or why
  the seam does not take it.
  """
  @spec signature(term()) :: {:ok, String.t(), [String.t()]} | {:error, String.t()}
  def signature(spelling) when is_binary(spelling) do
    with [_, ret, params] <- Regex.run(~r/\A\s*([^(]+?)\s*\((.*)\)\s*\z/s, spelling),
         params = String.trim(params),
         params = if(params in ["", "void"], do: [], else: Enum.map(String.split(params, ","), &String.trim/1)),
         false <- "..." in params and {:error, "a variadic function (…) is not called"},
         {:ok, ret} <- if(ret == "void", do: {:ok, "unit"}, else: fsharp_type(ret)),
         {:ok, ps} <- all(params) do
      {:ok, ret, ps}
    else
      {:error, _} = e -> e
      _ -> {:error, "not a function type: #{spelling}"}
    end
  end

  def signature(other), do: {:error, "no C signature: #{inspect(other)}"}

  defp all(params) do
    Enum.reduce_while(params, {:ok, []}, fn p, {:ok, acc} ->
      case fsharp_type(p) do
        {:ok, t} -> {:cont, {:ok, acc ++ [t]}}
        e -> {:halt, e}
      end
    end)
  end

  @doc "The F# type a C type taken by value is seen as (`const`, `signed`, a trailing `int` of `long int` left out)."
  @spec fsharp_type(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def fsharp_type(type) do
    case Map.fetch(@types, normalize(type)) do
      {:ok, t} -> {:ok, t}
      :error -> {:error, "the C type #{String.trim(type)} is not taken (integers, float, double, bool, by value)"}
    end
  end

  # as embody.c.fsx's `normalize`
  defp normalize(type) do
    type = String.trim(type)

    if type == "signed char" do
      type
    else
      words = type |> String.split() |> Enum.reject(&(&1 in ["const", "volatile", "signed"]))

      words =
        cond do
          words == ["unsigned"] -> ["unsigned", "int"]
          words == [] -> ["int"]
          length(words) > 1 and List.last(words) == "int" and Enum.any?(words, &(&1 in ["long", "short"])) -> Enum.drop(words, -1)
          true -> words
        end

      Enum.join(words, " ")
    end
  end

  defdelegate check(text), to: FSharp
end
