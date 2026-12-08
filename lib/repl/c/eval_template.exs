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
  (`fsharp_type/1`: pointers, structs, arrays) is not sent.

  **Outputs**: a node marked `"out:<position>"` (D-node-marks; from 0) has
  that parameter as an output, a pointer to a type taken: the call is the
  seam's `EmbodyC.callOut<bool * int * int> … [ 2; 3 ] [| inputs |]`, and the
  value the return and the outputs as an F# tuple (embody's protocol 2). The
  arguments are the inputs only. LLVM's code extractor makes functions of
  this shape (Chicomecoatl's derivative); C's own scanner marks none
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
    case signature(Map.get(entry, :anykey), outputs(entry)) do
      {:ok, _, _} -> FSharp.build(entry, &call_expression/1)
      {:error, reason} -> "Embody.fail #{Launch.string(entry.call_id)} #{Launch.string("the call was not sent: " <> reason)};;\n"
    end
  end

  @doc "The call as fsi compiles it: `EmbodyC.call<T> \"<id>\" xt_c_lib \"<signature>\" \"<name>\" [| box (a); … |]`."
  @spec call_expression(map()) :: String.t()
  def call_expression(%{call_id: id, name: name, args: args} = entry) do
    outs = outputs(entry)
    {:ok, value, _} = signature(Map.get(entry, :anykey), outs)
    boxed = Enum.map_join(args, "; ", &"box (#{&1})")
    common = "#{Launch.string(id)} xt_c_lib #{Launch.string(entry.anykey)} #{Launch.string(name)}"

    case outs do
      [] -> "EmbodyC.call<#{value}> #{common} [| #{boxed} |]"
      _ -> "EmbodyC.callOut<#{value}> #{common} [ #{Enum.join(outs, "; ")} ] [| #{boxed} |]"
    end
  end

  @doc "The output positions a node's marks name (`\"out:2\"`), sorted."
  @spec outputs(map()) :: [non_neg_integer()]
  def outputs(entry) do
    for("out:" <> n <- Map.get(entry, :marks) || [], {i, ""} <- [Integer.parse(n)], do: i) |> Enum.sort()
  end

  @doc """
  A function type as clang spells it (`int64_t (int64_t, int64_t)`), with
  the parameters at `outs` outputs (pointers): the F# type of the call's
  value (the return, `unit` for `void`; with outputs, the return and the
  outputs as a tuple, `bool * int * int`) and of its inputs, or why the seam
  does not take it.
  """
  @spec signature(term(), [non_neg_integer()]) :: {:ok, String.t(), [String.t()]} | {:error, String.t()}
  def signature(spelling, outs \\ [])

  def signature(spelling, outs) when is_binary(spelling) do
    with [_, ret, params] <- Regex.run(~r/\A\s*([^(]+?)\s*\((.*)\)\s*\z/s, spelling),
         params = String.trim(params),
         params = if(params in ["", "void"], do: [], else: Enum.map(String.split(params, ","), &String.trim/1)),
         false <- "..." in params and {:error, "a variadic function (…) is not called"},
         false <- Enum.find(outs, &(&1 >= length(params))) |> then(&(&1 != nil and {:error, "no parameter #{&1} to be an output"})),
         {:ok, ret} <- if(ret == "void", do: {:ok, nil}, else: fsharp_type(ret)),
         {:ok, inputs} <- all(for({p, i} <- Enum.with_index(params), i not in outs, do: p)),
         {:ok, outputs} <- all_outputs(for({p, i} <- Enum.with_index(params), i in outs, do: p)) do
      value =
        case Enum.reject([ret | outputs], &is_nil/1) do
          [] -> "unit"
          [one] -> one
          many -> Enum.join(many, " * ")
        end

      {:ok, value, inputs}
    else
      {:error, _} = e -> e
      _ -> {:error, "not a function type: #{spelling}"}
    end
  end

  def signature(other, _outs), do: {:error, "no C signature: #{inspect(other)}"}

  # an output is a pointer to a type taken
  defp all_outputs(params) do
    Enum.reduce_while(params, {:ok, []}, fn p, {:ok, acc} ->
      with "*" <- String.last(String.trim(p)),
           {:ok, t} <- fsharp_type(String.slice(String.trim(p), 0..-2//1)) do
        {:cont, {:ok, acc ++ [t]}}
      else
        {:error, _} = e -> {:halt, e}
        _ -> {:halt, {:error, "the output #{String.trim(p)} is not a pointer"}}
      end
    end)
  end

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
