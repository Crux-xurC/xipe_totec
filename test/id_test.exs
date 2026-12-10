ExUnit.start()

Code.require_file(Path.expand("../lib/home.exs", __DIR__))
Code.require_file(Path.expand("../lib/id.exs", __DIR__))

defmodule IdTest do
  use ExUnit.Case, async: true

  alias XipeTotec.Id

  test "ulid/1 is 26 characters of Crockford base32" do
    id = Id.ulid()
    assert String.length(id) == 26
    assert id =~ ~r/^[0-9A-HJKMNP-TV-Z]{26}$/
  end

  test "ulid/1 sorts lexicographically with its timestamp argument" do
    a = Id.ulid(1_000)
    b = Id.ulid(2_000)
    assert a < b
  end

  test "ulid/0 calls do not collide across many calls" do
    ids = for _ <- 1..1_000, do: Id.ulid()
    assert length(Enum.uniq(ids)) == 1_000
  end

  test "ids made in the same millisecond sort in the order they were made, also from several processes" do
    ids = for _ <- 1..500, do: Id.ulid(5_000)
    assert ids == Enum.sort(ids)
    assert length(Enum.uniq(ids)) == 500

    many = 1..8 |> Task.async_stream(fn _ -> for _ <- 1..200, do: Id.ulid(6_000) end) |> Enum.flat_map(fn {:ok, l} -> l end)
    assert length(Enum.uniq(many)) == 1_600
    assert hd(Enum.sort(many)) > List.last(ids)
  end

  test "a clock that steps back does not make an id sort before an earlier one" do
    a = Id.ulid(9_000_000)
    b = Id.ulid(8_000_000)
    assert a < b
  end

end
