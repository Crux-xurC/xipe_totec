defmodule XipeTotec.Home do
  @moduledoc """
  Where Xipe Totec keeps what it writes (D-state-place): never in its own
  directory, so that it can run from a read-only place (a Nix store path).

  | What | Where |
  |---|---|
  | the project registry (`<id>_<name>/project.json`, `table`, `book.jsonl`) | `$XDG_DATA_HOME/xipe_totec/project/` -- data a person keeps |
  | `selection.json`, `session.json`, `logging_buffer.txt` | `$XDG_STATE_HOME/xipe_totec/` |
  | `info.json` as `xipe refresh` writes it | `$XDG_STATE_HOME/xipe_totec/info.json`; read from there, else the one shipped beside `main.exs` |

  `XIPE_TOTEC_STATE_DIR=<dir>` puts all of them in one directory (`<dir>/project/`,
  `<dir>/selection.json` ...): tests, and several installations side by side.

  **The old place.** Until 2026-12-10 all of them were in the checkout's
  `tables/` (and `info.json` beside `main.exs`). While the new place has no
  registry and the checkout's `tables/project/` exists, the old place is
  used as it was (`mode/0` is `:old`), and `xipe migrate` moves it.
  """

  @code_root Path.expand("..", __DIR__)

  @doc "Xipe Totec's own directory (the code and the shipped files; may be read-only)."
  def code_root, do: @code_root

  @doc "The checkout's `tables/` (the old place)."
  def old_dir, do: Path.join(@code_root, "tables")

  @doc "`:dir` (XIPE_TOTEC_STATE_DIR), `:xdg`, or `:old` (the checkout's `tables/`, not moved yet)."
  def mode do
    cond do
      env("XIPE_TOTEC_STATE_DIR") -> :dir
      not File.dir?(Path.join(xdg_data(), "project")) and File.dir?(Path.join(old_dir(), "project")) -> :old
      true -> :xdg
    end
  end

  @doc "Where the registry and the other data a person keeps live (its parent)."
  def data_dir do
    case mode() do
      :dir -> Path.expand(env("XIPE_TOTEC_STATE_DIR"))
      :xdg -> xdg_data()
      :old -> old_dir()
    end
  end

  @doc "Where the state files live."
  def state_dir do
    case mode() do
      :dir -> Path.expand(env("XIPE_TOTEC_STATE_DIR"))
      :xdg -> xdg_state()
      :old -> old_dir()
    end
  end

  def registry, do: Path.join(data_dir(), "project")
  def session, do: Path.join(state_dir(), "session.json")
  def log_buffer, do: Path.join(state_dir(), "logging_buffer.txt")

  @doc "Where `selection.json` is for `registry`: the state directory for the default registry, else beside it (a registry of a test)."
  def selection(registry \\ registry()) do
    if Path.expand(registry) == Path.expand(registry()),
      do: Path.join(state_dir(), "selection.json"),
      else: Path.join(Path.dirname(registry), "selection.json")
  end

  @doc "The shipped `info.json`, beside `main.exs`."
  def shipped_info, do: Path.join(@code_root, "info.json")

  @doc "Where `xipe refresh` writes `info.json` (beside `main.exs` at the old place, as before)."
  def info_written do
    if mode() == :old, do: shipped_info(), else: Path.join(state_dir(), "info.json")
  end

  @doc "The `info.json` read: the one `xipe refresh` wrote, else the shipped one."
  def info do
    w = info_written()
    if File.regular?(w), do: w, else: shipped_info()
  end

  @doc """
  Moves the old place (`tables/`) to the new one, once (`opts`: `:old`,
  `:data`, `:state` -- other directories, for tests): `{:ok, [{from, to}]}`,
  or `{:error, message}` when there is nothing to move, the new place already
  has a registry, or a `xipe start` is running. `info.json` stays (it is
  shipped; `xipe refresh` writes the new place's).
  """
  def migrate(session_alive? \\ fn -> false end, opts \\ []) do
    home = env("XIPE_TOTEC_STATE_DIR")
    old = opts[:old] || old_dir()
    new_data = opts[:data] || if(home, do: Path.expand(home), else: xdg_data())
    new_state = opts[:state] || if(home, do: Path.expand(home), else: xdg_state())

    moves =
      [{"project", new_data}, {"selection.json", new_state}, {"logging_buffer.txt", new_state}]
      |> Enum.map(fn {name, dir} -> {Path.join(old, name), Path.join(dir, name)} end)
      |> Enum.filter(fn {from, _} -> File.exists?(from) end)

    cond do
      not File.dir?(Path.join(old, "project")) ->
        {:error, "nothing to move: no #{Path.join(old, "project")}"}

      File.exists?(Path.join(new_data, "project")) ->
        {:error, "#{Path.join(new_data, "project")} already exists: nothing moved (move by hand, or remove one)"}

      session_alive?.() ->
        {:error, "a xipe start is running: stop it first (its session.json is in #{old})"}

      true ->
        Enum.each(moves, fn {_, to} -> File.mkdir_p!(Path.dirname(to)) end)
        Enum.each(moves, fn {from, to} -> move!(from, to) end)
        {:ok, moves}
    end
  end

  # a rename, else (another file system) a copy and then the old one removed
  defp move!(from, to) do
    case File.rename(from, to) do
      :ok ->
        :ok

      {:error, :exdev} ->
        File.cp_r!(from, to)
        File.rm_rf!(from)
        :ok

      {:error, reason} ->
        raise "cannot move #{from} to #{to}: #{:file.format_error(reason)}"
    end
  end

  defp xdg_data, do: Path.join(xdg("XDG_DATA_HOME", ".local/share"), "xipe_totec")
  defp xdg_state, do: Path.join(xdg("XDG_STATE_HOME", ".local/state"), "xipe_totec")

  defp xdg(var, fallback) do
    case env(var) do
      nil -> Path.join(System.user_home!(), fallback)
      d -> d
    end
  end

  defp env(var) do
    case System.get_env(var) do
      v when is_binary(v) and v != "" -> v
      _ -> nil
    end
  end
end
