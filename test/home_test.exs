ExUnit.start()

Code.require_file(Path.expand("../lib/home.exs", __DIR__))

# D-state-place: Xipe Totec writes nothing into its own directory; XIPE_TOTEC_STATE_DIR puts everything in
# one; the old tables/ is moved once by `xipe migrate`.
defmodule XipeTotec.HomeTest do
  use ExUnit.Case, async: false
  alias XipeTotec.Home

  setup do
    base = Path.join(System.tmp_dir!(), "xipe-home-#{System.unique_integer([:positive])}")
    File.mkdir_p!(base)
    prev = Map.new(~w(XIPE_TOTEC_STATE_DIR XDG_DATA_HOME XDG_STATE_HOME), &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(prev, fn {k, v} -> if v, do: System.put_env(k, v), else: System.delete_env(k) end)
      File.rm_rf!(base)
    end)

    %{base: base}
  end

  test "XIPE_TOTEC_STATE_DIR: everything in one directory", %{base: base} do
    System.put_env("XIPE_TOTEC_STATE_DIR", base)
    assert Home.mode() == :dir
    assert Home.registry() == Path.join(base, "project")
    assert Home.selection() == Path.join(base, "selection.json")
    assert Home.session() == Path.join(base, "session.json")
    assert Home.log_buffer() == Path.join(base, "logging_buffer.txt")
    assert Home.info_written() == Path.join(base, "info.json")
  end

  test "the XDG places: data for the projects, state for the rest", %{base: base} do
    System.delete_env("XIPE_TOTEC_STATE_DIR")
    System.put_env("XDG_DATA_HOME", Path.join(base, "data"))
    System.put_env("XDG_STATE_HOME", Path.join(base, "state"))
    # the new place has a registry: never the old one, whatever the checkout has
    File.mkdir_p!(Path.join([base, "data", "xipe_totec", "project"]))
    assert Home.mode() == :xdg
    assert Home.registry() == Path.join([base, "data", "xipe_totec", "project"])
    assert Home.selection() == Path.join([base, "state", "xipe_totec", "selection.json"])
    assert Home.session() == Path.join([base, "state", "xipe_totec", "session.json"])
    # a registry of a test's own keeps its selection beside it
    assert Home.selection(Path.join(base, "t/project")) == Path.join(base, "t/selection.json")
  end

  test "info.json: the one refresh wrote, else the shipped one", %{base: base} do
    System.put_env("XIPE_TOTEC_STATE_DIR", base)
    assert Home.info() == Home.shipped_info()
    File.write!(Path.join(base, "info.json"), "{}")
    assert Home.info() == Path.join(base, "info.json")
  end

  test "migrate: the old place's projects, selection and lines to the new place, once", %{base: base} do
    old = Path.join(base, "tables")
    File.mkdir_p!(Path.join([old, "project", "001_calc"]))
    File.write!(Path.join([old, "project", "001_calc", "project.json"]), "{}")
    File.write!(Path.join(old, "selection.json"), ~s({"project":"001"}))
    File.write!(Path.join(old, "session.json"), "{}")
    opts = [old: old, data: Path.join(base, "data"), state: Path.join(base, "state")]

    assert {:error, "a xipe start is running" <> _} = Home.migrate(fn -> true end, opts)
    assert File.dir?(Path.join(old, "project"))

    assert {:ok, moves} = Home.migrate(fn -> false end, opts)
    assert length(moves) == 2
    assert File.regular?(Path.join([base, "data", "project", "001_calc", "project.json"]))
    assert File.read!(Path.join([base, "state", "selection.json"])) == ~s({"project":"001"})
    refute File.exists?(Path.join(old, "project"))

    # nothing left to move; and never over a registry already there
    assert {:error, "nothing to move" <> _} = Home.migrate(fn -> false end, opts)
    File.mkdir_p!(Path.join(old, "project"))
    assert {:error, _} = Home.migrate(fn -> false end, opts)
    assert File.regular?(Path.join([base, "data", "project", "001_calc", "project.json"]))
  end
end
