defmodule XipeTotec.Records do
  @moduledoc """
  The evaluation records (D-eval-record) and what a recorded pass left
  behind: where they are, what is in them, and taking them away.

  A recorded pass leaves three things, all disposable:

    * its record, `<dir>/<pass id>_<language>.jsonl` (`Repl.Sender.Record`);
    * the temporary directories its REPL was started from (scripts-mode's
      copies, a build, a start script), made in the record's work
      directory `<dir>/<record id>.work/` (`Repl.TempRoot`) and kept
      instead of removed after the pass, so the record's `launch` can be
      started again; the record's `pass` line names them (`kept`);
    * processes the REPL started that are still running after it ended:
      the REPL is started with `#{"XIPE_TOTEC_RECORD"}=<record id>` in its
      environment, which every process it starts inherits (unless it clears
      its environment), so they are found by that mark in
      `/proc/<pid>/environ` -- also those that left its process group
      (`setsid`, a daemon), which ending the group does not reach.

  `dir/0` is fixed (Xipe Totec's choice, not the person's), so `list/1`
  and `discard/2` need no directory: `$XDG_RUNTIME_DIR/xipe_totec_records`
  (else `/tmp/xipe_totec_records`), or `XIPE_TOTEC_RECORDS_DIR`. Not the
  system temp of the process (`TMPDIR`): under `nix develop` it is a
  directory of that shell, gone when the shell ends -- for the CLI, after
  every command. Both places are cleared by a reboot. Linux only for the
  processes (`/proc`).
  """

  @marker "XIPE_TOTEC_RECORD"

  @doc "Where records are written: `XIPE_TOTEC_RECORDS_DIR`, else `$XDG_RUNTIME_DIR/xipe_totec_records`, else `/tmp/xipe_totec_records`."
  @spec dir() :: Path.t()
  def dir do
    System.get_env("XIPE_TOTEC_RECORDS_DIR") || Path.join(System.get_env("XDG_RUNTIME_DIR") || "/tmp", "xipe_totec_records")
  end

  @doc "The environment variable a recorded REPL carries (its value: the record's id)."
  def marker, do: @marker

  @doc "A record's id: its file name without `.jsonl` (`<pass id>_<language>`)."
  def id(pass_id, language), do: "#{pass_id}_#{language}"

  # ---- what is there -------------------------------------------------------

  @doc """
  Every record in `dir`, oldest first: `id`, `file`, `pass`, `language`,
  `project`, `started_at`, `complete` (has its `end` line), `results`
  (outcome => count), `died` (the sessions that ended by themselves:
  an `exit` before any `kill`/`interrupt` of that session), `kept`
  (`path`, `bytes`; `nil` when already gone) and `running` (the marked
  processes alive now).
  """
  @spec list(Path.t()) :: [map()]
  def list(dir \\ dir()) do
    alive = marked_processes()

    dir
    |> files()
    |> Enum.map(&summary(&1, alive))
    |> Enum.sort_by(&{&1["started_at"] || "", &1["id"]})
  end

  defp files(dir) do
    case File.ls(dir) do
      {:ok, names} -> for n <- names, String.ends_with?(n, ".jsonl"), do: Path.join(dir, n)
      {:error, _} -> []
    end
  end

  defp summary(file, alive) do
    lines = read_lines(file)
    id = Path.basename(file, ".jsonl")
    pass = Enum.find(lines, %{}, &(&1["type"] == "pass"))

    %{
      "id" => id,
      "file" => file,
      "pass" => pass["pass"],
      "language" => pass["language"],
      "project" => pass["project"],
      "started_at" => pass["started_at"],
      "complete" => Enum.any?(lines, &(&1["type"] == "end")),
      "results" => lines |> Enum.filter(&(&1["type"] == "result")) |> Enum.frequencies_by(& &1["outcome"]),
      "died" => died(lines),
      "kept" => for(p <- pass["kept"] || [], do: %{"path" => p, "bytes" => bytes(p)}),
      "running" => for({pid, ^id, info} <- alive, do: Map.put(info, "pid", pid))
    }
  end

  defp died(lines) do
    {_, out} =
      Enum.reduce(lines, {MapSet.new(), []}, fn
        %{"type" => t, "session" => s}, {stopped, out} when t in ["kill", "interrupt"] -> {MapSet.put(stopped, s), out}
        %{"type" => "exit", "session" => s} = e, {stopped, out} ->
          if MapSet.member?(stopped, s), do: {stopped, out}, else: {stopped, out ++ [Map.take(e, ["session", "status", "signal"])]}
        _, acc -> acc
      end)

    out
  end

  defp read_lines(file) do
    case File.read(file) do
      {:ok, text} ->
        for line <- String.split(text, "\n", trim: true), match?({:ok, %{}}, JSON.decode(line)), do: JSON.decode!(line)

      {:error, _} ->
        []
    end
  end

  defp bytes(path) do
    case File.lstat(path) do
      {:ok, %{type: :directory}} ->
        path |> File.ls!() |> Enum.map(&bytes(Path.join(path, &1))) |> Enum.map(&(&1 || 0)) |> Enum.sum()

      {:ok, %{size: size}} ->
        size

      {:error, _} ->
        nil
    end
  rescue
    _ -> nil
  end

  # ---- the marked processes --------------------------------------------------

  @doc """
  The running processes whose environment carries the mark:
  `[{pid, record id, %{"args", "pgid", "sid"}}]`. Processes of other users,
  or gone while being read, are passed over.
  """
  @spec marked_processes() :: [{integer(), String.t(), map()}]
  def marked_processes do
    case File.ls("/proc") do
      {:ok, names} ->
        for name <- names, Regex.match?(~r/^\d+$/, name), pid = String.to_integer(name), pid != own_pid(),
            {:ok, id} <- [mark_of(pid)], do: {pid, id, info(pid)}

      {:error, _} ->
        []
    end
  end

  @doc "The record id a process's environment carries, read now: `{:ok, id}` or `:none`."
  def mark_of(pid) do
    prefix = @marker <> "="

    with {:ok, env} <- File.read("/proc/#{pid}/environ"),
         "" <> _ = var <- env |> String.split(<<0>>) |> Enum.find(&String.starts_with?(&1, prefix)) do
      {:ok, String.replace_prefix(var, prefix, "")}
    else
      _ -> :none
    end
  end

  defp info(pid) do
    args =
      case File.read("/proc/#{pid}/cmdline") do
        {:ok, text} -> text |> String.split(<<0>>, trim: true) |> Enum.join(" ")
        _ -> nil
      end

    # /proc/<pid>/stat: "pid (comm) state ppid pgrp session ..." -- comm may hold spaces
    {pgid, sid} =
      with {:ok, stat} <- File.read("/proc/#{pid}/stat"),
           [_, rest] <- String.split(stat, ") ", parts: 2),
           [_state, _ppid, pgrp, session | _] <- String.split(rest, " ") do
        {String.to_integer(pgrp), String.to_integer(session)}
      else
        _ -> {nil, nil}
      end

    %{"args" => args, "pgid" => pgid, "sid" => sid}
  end

  defp own_pid, do: :os.getpid() |> List.to_integer()

  # ---- taking it away --------------------------------------------------------

  @doc """
  Takes away records -- `ids`, or `:all` of `dir` -- and what each left
  behind: its marked processes (each one's mark read again just before it
  is killed, so a pid reused by another process is left alone), its kept
  directories (only directories named `xipe_totec_…`, as every language's
  are: a record edited by hand cannot make it remove anything else), and
  the file.
  Returns one map per record: `id`, `killed` (pids), `removed` (paths),
  and `unknown` for an id with no record.
  """
  @spec discard([String.t()] | :all, Path.t()) :: [map()]
  def discard(ids, dir \\ dir()) do
    ids = if ids == :all, do: Enum.map(files(dir), &Path.basename(&1, ".jsonl")), else: ids

    for id <- ids do
      file = Path.join(dir, id <> ".jsonl")

      if Path.basename(id) != id or not File.regular?(file) do
        %{"id" => id, "unknown" => true}
      else
        pass = file |> read_lines() |> Enum.find(%{}, &(&1["type"] == "pass"))
        killed = kill_marked(id)
        removed = for p <- pass["kept"] || [], removable?(p), match?({:ok, _}, File.rm_rf(p)), do: p
        # the record's work directory, where its kept directories were made
        work = Path.join(dir, id <> ".work")
        removed = if File.dir?(work) and match?({:ok, _}, File.rm_rf(work)), do: removed ++ [work], else: removed
        File.rm(file)
        %{"id" => id, "killed" => killed, "removed" => removed}
      end
    end
  end

  defp kill_marked(id) do
    for {pid, ^id, _} <- marked_processes(), mark_of(pid) == {:ok, id} do
      System.cmd("kill", ["-KILL", Integer.to_string(pid)], stderr_to_stdout: true)
      pid
    end
  end

  defp removable?(path) when is_binary(path) do
    Path.type(path) == :absolute and String.starts_with?(Path.basename(path), "xipe_totec_") and File.dir?(path)
  end

  defp removable?(_), do: false
end
