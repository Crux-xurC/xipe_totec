Code.require_file("elixir.exs", __DIR__)

defmodule XipeTotec.Repl.Eval.FieldDrip.C do
  @moduledoc """
  C's `FieldDrip`: `embody.fsx` (with C's seam `embody.c.fsx`) writes the
  same `repr=`/`type=`/`compare=`/`display=` body every language does, so
  the reading is Elixir's. `type` is the F# type the C value is seen as
  (`int64` for `int64_t`, `float` for `double`, `bool`, `unit` for `void`).
  """

  @behaviour XipeTotec.Repl.Eval.FieldDrip

  @impl true
  defdelegate parse(body), to: XipeTotec.Repl.Eval.FieldDrip.Elixir
end
