defmodule XipeTotec.Id do
  @moduledoc """
  ULID generation: a time-sortable, unique value that is never derived
  from a name or path -- the ID is the entity's actual identity.

  Every module here is namespaced under `XipeTotec.*`: the scanner compiles
  the *target* project's modules into this same BEAM to trace them, so an
  unnamespaced `Book` or `Id` could be silently redefined by a target that
  defines one itself.
  """

  import Bitwise

  @crockford ~c"0123456789ABCDEFGHJKMNPQRSTVWXYZ"
  @crockford_chars @crockford |> Enum.map(&<<&1>>) |> List.to_tuple()

  @doc """
  A 26-character Crockford-base32 ULID: 48-bit millisecond timestamp
  (10 chars), then 80 bits made of a 16-bit sequence and 64 bits of
  randomness (16 chars).

  Monotonic within this BEAM: the sequence counts the ids made in the
  same millisecond, so ids sort in the order they were made -- rows added
  by one `xipe do` chain are evaluated in that order (a pass runs its rows
  in id order). Past 65,535 in one millisecond the sequence carries into
  the timestamp, a millisecond early. Ids made in the same millisecond by
  two processes (the CLI and the server) are still in no set order.
  """
  def ulid(now_ms \\ System.system_time(:millisecond)) do
    {ms, seq} = next(now_ms)
    encode(ms, 10) <> encode(seq <<< 64 ||| random_64(), 16)
  end

  defp random_64, do: :rand.uniform(1 <<< 64) - 1

  # one integer, ms <<< 16 ||| seq, moved forward atomically: the same
  # millisecond (or an earlier one: the clock stepped back) takes the next
  # sequence, a later one starts at 0
  defp next(now_ms) do
    ref = counter()
    loop(ref, :atomics.get(ref, 1), now_ms <<< 16)
  end

  defp loop(ref, old, fresh) do
    new = if fresh > old, do: fresh, else: old + 1

    case :atomics.compare_exchange(ref, 1, old, new) do
      :ok -> {new >>> 16, new &&& 0xFFFF}
      actual -> loop(ref, actual, fresh)
    end
  end

  defp counter do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        ref = :atomics.new(1, signed: false)
        # two processes racing here: the first one put is kept
        :global.trans({__MODULE__, self()}, fn ->
          case :persistent_term.get(__MODULE__, nil) do
            nil -> :persistent_term.put(__MODULE__, ref) && ref
            kept -> kept
          end
        end)
        :persistent_term.get(__MODULE__)

      ref ->
        ref
    end
  end

  defp encode(n, len) do
    for i <- (len - 1)..0//-1, into: "" do
      elem(@crockford_chars, n |> bsr(i * 5) |> band(0x1F))
    end
  end
end
