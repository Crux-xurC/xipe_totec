Code.require_file("sender.exs", __DIR__)
Code.require_file("sender_direct.exs", __DIR__)
Code.require_file("../records.exs", __DIR__)

defmodule XipeTotec.Repl.Sender.Record do
  @moduledoc """
  A `Repl.Sender` put in front of another (`Sender.Direct` by default) when
  an evaluation is asked with `record` (D-eval-record): it passes
  everything on unchanged and writes down, as it happens, what the REPL was
  started with, what was written to it, what it printed and how it ended.
  The record's other lines -- the pass, what was planned, the results --
  are `Runner`'s (`begin/4`, `finish/2`).

  The format: `document/verification/lib-repl-sender_record.exs.md`.

  ## Where the log is

  A `Sender` is a module, called with the launch message or a handle
  only, so the open record is kept in the process dictionary of the
  process that runs the pass (`Evaluator.run_pass/3` runs synchronously in
  it): `begin/4` puts it there and `finish/2` takes it away. Every call
  of this module comes from that process.

  ## Output

  The inner Sender sends its output to whoever called its `send/1`. Here
  that is a small process of this module (one per session), which writes
  each piece to the record and passes the message on unchanged -- same
  handle, same shape -- to the pass process. It asks the inner Sender to
  report the process (`"report_process"`): `{:spawned, ...}` gives the
  `launch` line what was really started (`eval.wrap`'s command and the
  files included), `{:ended, ...}` the `exit` line with the signal's name.
  An inner Sender that does not report (a test's fake) gets a `launch`
  line from the message instead, and no `exit` line.

  ## What the REPL leaves running

  The REPL is started with `XIPE_TOTEC_RECORD=<record id>` added to its
  environment (`Records.marker/0`). After each session ends, the processes
  still running with that mark are written as a `left` line;
  `Records.discard/2` ends them. In a scope (`Repl.Scope`, D-repl-scope)
  nothing is left: the `exit` line's `ended_with` names what the scope
  still held when the REPL ended, which was ended with it. Without a scope,
  a child that left the REPL's group runs on, and is found by the mark.
  """

  @behaviour XipeTotec.Repl.Sender

  @key :xipe_totec_eval_record
  @format 1

  # ---- the record as a whole (Runner) ----------------------------------------

  @doc """
  Opens `<dir>/<pass id>_<language>.jsonl` (one pass of one language;
  the languages of a request run side by side under one pass id) and
  writes the `pass` line (`pass`: `%{pass:, language:, project:, kept:}`,
  `kept` the temporary paths the pass keeps for its `launch`) and one
  `entry` line per planned row (`entries`: `%{call:, code:, refs:,
  timeout_ms:}`). `inner` is the Sender this one passes everything to.
  `{:ok, path}` or `{:error, reason}`.
  """
  @spec begin(Path.t(), map(), [map()], module()) :: {:ok, Path.t()} | {:error, term()}
  def begin(dir, pass, entries, inner) do
    id = XipeTotec.Records.id(pass.pass, pass.language)
    path = Path.join(dir, id <> ".jsonl")

    with :ok <- File.mkdir_p(dir),
         {:ok, io} <- File.open(path, [:write, :binary]) do
      log = %{io: io, t0: System.monotonic_time(:millisecond)}
      Process.put(@key, %{log: log, id: id, inner: inner, sessions: %{}, n: 0, relays: []})

      line(log, %{"type" => "pass", "format" => @format, "pass" => pass.pass, "language" => pass.language,
                  "project" => pass.project, "kept" => Map.get(pass, :kept, []),
                  "started_at" => DateTime.utc_now() |> DateTime.to_iso8601()})

      for e <- entries,
          do: line(log, %{"type" => "entry", "call" => e.call, "code" => e.code, "refs" => e.refs, "timeout_ms" => e.timeout_ms})

      {:ok, path}
    end
  end

  @doc """
  Writes the last lines and closes the record: `{:ok, results}` (the pass's
  results, `Evaluator.run_pass/3`'s) as `result` lines, `{:cancelled}` as
  `cancelled`, `{:failed, message}` as `failed`; then `end`.
  """
  def finish(state, outcome) do
    case Process.delete(@key) do
      nil ->
        :ok

      %{log: log, relays: relays} ->
        # each session's relay writes its last lines (exit, left) after the
        # session ended: wait for them before the file closes
        for pid <- relays do
          ref = Process.monitor(pid)

          receive do
            {:DOWN, ^ref, :process, _, _} -> :ok
          after
            3_000 -> Process.demonitor(ref, [:flush])
          end
        end

        case {state, outcome} do
          {:ok, results} -> for r <- results, do: line(log, result_line(r))
          {:cancelled, _} -> line(log, %{"type" => "cancelled"})
          {:failed, message} -> line(log, %{"type" => "failed", "reason" => message})
        end

        line(log, %{"type" => "end"})
        File.close(log.io)
    end
  end

  @doc "Closes a record left open (the pass raised): no `end` line, so a reader sees it was cut short."
  def abandon do
    case Process.delete(@key) do
      %{log: log} -> File.close(log.io)
      nil -> :ok
    end
  end

  defp result_line(%{call_id: id, outcome: outcome} = r) do
    base = %{"type" => "result", "call" => id, "session_gen" => r[:session_gen]}

    case outcome do
      {:ok, %{repr: repr, display: display, type: type} = v} ->
        Map.merge(base, %{"outcome" => "ok", "result" => display, "result_type" => type, "repr" => repr,
                          "compare" => r[:compare], "bin" => v[:bin]})

      {:error, reason} ->
        Map.merge(base, %{"outcome" => "error", "error" => if(is_binary(reason), do: reason, else: inspect(reason))})

      {:skipped, ref} ->
        Map.merge(base, %{"outcome" => "skipped", "ref" => ref})

      atom when atom in [:timeout, :max_heap, :aborted] ->
        Map.put(base, "outcome", Atom.to_string(atom))
    end
  end

  # ---- the Sender ------------------------------------------------------------

  @impl true
  def send(message) do
    %{log: log, id: id, inner: inner, n: n} = state = Process.get(@key)
    n = n + 1
    caller = self()
    # the mark every process the REPL starts inherits
    message = Map.update(message, "env", %{XipeTotec.Records.marker() => id}, &Map.put(&1, XipeTotec.Records.marker(), id))

    proxy =
      spawn_link(fn ->
        reply = inner.send(Map.put(message, "report_process", true))
        Kernel.send(caller, {self(), :started, reply})

        case reply do
          {:ok, handle} -> relay(handle, caller, log, n, id, message)
          _ -> :ok
        end
      end)

    receive do
      {^proxy, :started, {:ok, handle}} ->
        Process.put(@key, %{state | n: n, sessions: Map.put(state.sessions, handle, n), relays: [proxy | state.relays]})
        {:ok, handle}

      {^proxy, :started, error} ->
        error
    end
  end

  @impl true
  def write(handle, text) do
    note(handle, "send", %{"text" => text})
    inner().write(handle, text)
  end

  @impl true
  def kill(handle) do
    note(handle, "kill", %{})
    inner().kill(handle)
  end

  @impl true
  def interrupt(handle) do
    note(handle, "interrupt", %{})
    inner().interrupt(handle)
  end

  defp inner, do: Process.get(@key).inner

  defp note(handle, type, fields) do
    case Process.get(@key) do
      %{log: log, sessions: %{^handle => n}} -> line(log, Map.merge(fields, %{"type" => type, "session" => n}))
      _ -> :ok
    end
  end

  # the session's output, written down and passed on; ends after XT_EXIT
  defp relay(handle, caller, log, n, id, message) do
    ref = Process.monitor(handle)

    receive do
      {^handle, {:spawned, info}} -> launch_line(log, n, info, message)
    after
      0 -> launch_line(log, n, Map.take(message, ["argv", "cwd", "env"]), message)
    end

    relay_loop(handle, ref, caller, log, n, false)
    left(log, n, id)
  end

  # after the session ended (and its group with it, :kill_group): what is
  # still running with its mark
  defp left(log, n, id) do
    Process.sleep(200)
    processes = for {pid, ^id, info} <- XipeTotec.Records.marked_processes(), do: Map.put(info, "pid", pid)
    line(log, %{"type" => "left", "session" => n, "processes" => processes})
  end

  defp launch_line(log, n, info, message) do
    line(log, Map.merge(info, %{"type" => "launch", "session" => n, "message" => Map.delete(message, "report_process")}))
  end

  defp relay_loop(handle, ref, caller, log, n, ended?) do
    receive do
      {^handle, {:ended, ending}} ->
        line(log, Map.merge(ending, %{"type" => "exit", "session" => n}))
        relay_loop(handle, ref, caller, log, n, true)

      {^handle, {:data, chunk}} = msg ->
        # after {:ended}, the data is the Sender's own XT_EXIT marker, not the REPL's
        unless ended? or String.starts_with?(chunk, "XT_EXIT "), do: line(log, %{"type" => "output", "session" => n, "text" => chunk})
        Kernel.send(caller, msg)
        if ended? or String.starts_with?(chunk, "XT_EXIT "), do: :ok, else: relay_loop(handle, ref, caller, log, n, ended?)

      {:DOWN, ^ref, :process, _, _} ->
        :ok
    end
  end

  # best effort from a relay: a record closed under it (finish/2 waited
  # its 3 s) must not take the pass down
  defp line(%{io: io, t0: t0}, map) do
    IO.binwrite(io, [JSON.encode!(Map.put(map, "t", System.monotonic_time(:millisecond) - t0)), "\n"])
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end
end
