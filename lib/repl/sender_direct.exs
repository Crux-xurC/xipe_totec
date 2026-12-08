Code.require_file("sender.exs", __DIR__)
Code.require_file("../project_env.exs", __DIR__)
Code.require_file("scope.exs", __DIR__)

defmodule XipeTotec.Repl.Sender.Direct do
  @moduledoc """
  Default `Repl.Sender`: spawns the process locally via `erlexec`
  (`:exec.run/2`), in its own process group (`{:group, 0}`), so a Ctrl-C
  on xipe_totec's own CLI process does not hit the REPL. `kill/1` and
  `interrupt/1` signal the REPL's own process (erlexec does not signal the
  group for a positive OS pid); `:kill_group` makes the end of that
  process -- killed, or dead by itself -- take the rest of its group with
  it, so a REPL that forks children (`iex -S mix`'s build step, a start
  script's `dotnet build`) does not leave them running.

  A child that leaves the group (`setsid`, a daemon, a build server started
  detached) is out of the group's reach. So the REPL is also started in a
  scope of its own (`Repl.Scope`, a cgroup, D-repl-scope) when the machine
  has one to give: `kill/1`, and the REPL's end by itself, end the whole
  scope too. Without it, such a child runs on.

  The returned `handle` is a `GenServer` pid, not the erlexec ospid:
  `Repl.Sender`'s contract requires exit to show up as an `"XT_EXIT
  <status>"` marker inside the ordinary `:data` stream, and
  `write/2`/`kill/1`/`interrupt/1` to work against the same handle -- so
  this module owns the ospid privately and exposes only the generic
  contract.

  Not supervised: if the caller dies without calling `kill/1`, this
  GenServer (and the OS process group under it) is orphaned.
  """

  use GenServer

  @behaviour XipeTotec.Repl.Sender

  @sigint 2
  @sigkill 9

  @impl XipeTotec.Repl.Sender
  def send(%{"kind" => "repl/launch", "argv" => [exe | args], "env" => env, "cwd" => cwd} = message)
      when is_binary(exe) and is_list(args) and is_map(env) and is_binary(cwd) do
    # a PATH in env (the project's environment, ProjectEnv) is where the
    # project's own REPL is found
    # message["wrap"] (the project's eval.wrap, D-eval-wrap) goes in front:
    # the REPL is started by that command, e.g. inside forbidden's wall
    with {:ok, path} <- executable(exe, env),
         {:ok, wrap} <- wrap(Map.get(message, "wrap", []), env) do
      files = Map.get(message, "files", [])
      spawn_args = with_files(args, files)
      argv = Enum.map(wrap ++ [path | spawn_args], &String.to_charlist/1)
      # binaries, not charlists: erlexec refuses a flake's environment
      # (empty values, UTF-8 text) passed as charlists, and accepts the
      # same values as binaries
      exec_env = Map.to_list(env)
      # the scope goes outermost (around eval.wrap's command too): it holds
      # whatever the wall starts as well
      scope = if XipeTotec.Repl.Scope.available?(), do: XipeTotec.Repl.Scope.new_name()
      start_linked({argv, scope, cwd, exec_env, self(), Map.get(message, "report_process", false)})
    end
  end

  def send(other), do: {:error, {:unsupported_message, other}}

  defp executable(exe, env) do
    case XipeTotec.ProjectEnv.find_executable(exe, env) do
      nil -> {:error, {:executable_not_found, exe}}
      path -> {:ok, path}
    end
  end

  # the wrapping command's first word: in the project's environment, else in
  # Xipe Totec's own (a wall is this machine's tool, not the project's -- an
  # env.path of `replace` would otherwise hide it)
  @doc false
  def wrap([], _env), do: {:ok, []}

  def wrap([exe | args], env) when is_binary(exe) do
    case XipeTotec.ProjectEnv.find_executable(exe, env) || System.find_executable(exe) do
      nil -> {:error, {:executable_not_found, "#{exe} (eval.wrap)"}}
      path -> {:ok, [path | args]}
    end
  end

  def wrap(other, _env), do: {:error, {:bad_wrap, other}}


  # GenServer.start_link/2, except that a spawn failure comes back only as
  # `{:error, {:spawn_failed, reason}}`. init/1 stopping makes the new
  # process exit, and that exit signal would otherwise take the caller (the
  # CLI, a server's pass process) down with it -- it is caught here, for
  # the duration of the start only, and discarded.
  defp start_linked(arg) do
    trapping = Process.flag(:trap_exit, true)

    try do
      case GenServer.start_link(__MODULE__, arg) do
        {:ok, pid} ->
          {:ok, pid}

        {:error, reason} ->
          receive do
            {:EXIT, _pid, _} -> :ok
          after
            0 -> :ok
          end

          {:error, reason}
      end
    after
      Process.flag(:trap_exit, trapping)
    end
  end

  # See ../sender_direct.exs (Port version)'s own note, still true here:
  # a handle can legitimately already be gone by the time write/2,
  # kill/1, or interrupt/1 is called -- a raw GenServer.call/2 to a dead
  # pid exits with {:noproc, _} rather than returning an error value.
  # write/2 on a dead handle reports it as an ordinary {:error, :noproc}
  # (nothing to write to); kill/1 and interrupt/1 on one instead return
  # plain :ok -- the session is already gone either way.
  @impl XipeTotec.Repl.Sender
  def write(handle, text) when is_binary(text) do
    GenServer.call(handle, {:write, text})
  catch
    :exit, {:noproc, _} -> {:error, :noproc}
  end

  @impl XipeTotec.Repl.Sender
  def kill(handle) do
    GenServer.call(handle, :kill)
  catch
    :exit, {:noproc, _} -> :ok
  end

  @impl XipeTotec.Repl.Sender
  def interrupt(handle) do
    GenServer.call(handle, :interrupt)
  catch
    :exit, {:noproc, _} -> :ok
  end

  # `message["files"]` is plain data, opaque to `Repl.Launch` -- this
  # sender decides the only thing it means for *this* delivery mechanism:
  # one `-r <file>` pair per file, inserted before the rest of argv (so it
  # works whether `args` came from the mix-mode default or a scripts-mode
  # override). Exposed (not `defp`) so this decision is unit-testable
  # without spawning a real process.
  @spec with_files([String.t()], [String.t()]) :: [String.t()]
  def with_files(args, files), do: Enum.flat_map(files, &["-r", &1]) ++ args

  # ---------------------------------------------------------------------
  # GenServer: privately owns the real erlexec ospid, translates its
  # native message shapes into Repl.Sender's single `{handle, {:data,
  # ...}}` contract (sender.exs has the full rationale).
  # ---------------------------------------------------------------------

  @impl GenServer
  def init({argv, scope, cwd, env, caller, report?}) do
    case Application.ensure_all_started(:erlexec) do
      {:ok, _} -> :ok
      {:error, r} -> raise "erlexec failed to start: #{inspect(r)}"
    end

    opts = [:stdin, :stdout, :stderr, :monitor, {:group, 0}, :kill_group, {:cd, String.to_charlist(cwd)}, {:env, env}]

    run_argv = if scope, do: argv |> Enum.map(&List.to_string/1) |> XipeTotec.Repl.Scope.wrap(scope) |> Enum.map(&String.to_charlist/1), else: argv

    case :exec.run(run_argv, opts) do
      {:ok, _pid, ospid} ->
        # "report_process" (D-eval-record's recording Sender asks for it):
        # what was started (the REPL's own argv, without the scope: started
        # again, it gets a scope of its own), and later how it ended, as
        # messages of their own
        if report?,
          do: Kernel.send(caller, {self(), {:spawned, %{"argv" => Enum.map(argv, &List.to_string/1), "cwd" => cwd, "env" => Map.new(env), "scope" => scope}}})

        {:ok, %{ospid: ospid, scope: scope, caller: caller, report?: report?}}
      {:error, reason} -> {:stop, {:spawn_failed, reason}}
    end
  end

  @impl GenServer
  def handle_call({:write, text}, _from, %{ospid: ospid} = state) do
    case :exec.send(ospid, text) do
      :ok -> {:reply, :ok, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  # Group-wide SIGKILL: `{:group, 0}` at spawn (init/1) is what makes this
  # reach children the direct ospid alone wouldn't (see moduledoc).
  # `:exec.stop/1` exists as a higher-level "try graceful, escalate"
  # helper built into erlexec itself, but `Evaluator` already owns that
  # escalation (`interrupt/1` first, `kill/1` as the guaranteed fallback)
  # -- this callback itself stays a single unconditional SIGKILL.
  def handle_call(:kill, _from, %{ospid: ospid} = state) do
    _ = :exec.kill(ospid, @sigkill)
    stop_scope(state)
    {:reply, :ok, state}
  end

  def handle_call(:interrupt, _from, %{ospid: ospid} = state) do
    case :exec.kill(ospid, @sigint) do
      :ok -> {:reply, :ok, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl GenServer
  def handle_info({:stdout, ospid, bin}, %{ospid: ospid, caller: caller} = state) do
    Kernel.send(caller, {self(), {:data, bin}})
    {:noreply, state}
  end

  # stderr forwarded the same way stdout is: erlexec keeps them as separate
  # message tags, so this module merges them into one stream here, for every
  # downstream consumer (Scan/Parser do not distinguish the two).
  def handle_info({:stderr, ospid, bin}, %{ospid: ospid, caller: caller} = state) do
    Kernel.send(caller, {self(), {:data, bin}})
    {:noreply, state}
  end

  def handle_info({:DOWN, ospid, :process, _pid, reason}, %{ospid: ospid, caller: caller} = state) do
    # what the scope still held when the REPL ended (reported), then ended
    ended_with = if state.report? and state.scope, do: XipeTotec.Repl.Scope.processes(state.scope), else: []
    stop_scope(state)
    if state.report?, do: Kernel.send(caller, {self(), {:ended, Map.put(ending(reason), "ended_with", ended_with)}})
    Kernel.send(caller, {self(), {:data, "XT_EXIT #{exit_status_of(reason)}\n"}})
    {:stop, :normal, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp stop_scope(%{scope: nil}), do: :ok
  defp stop_scope(%{scope: scope}), do: XipeTotec.Repl.Scope.stop(scope)

  # erlexec's raw :DOWN reason: a clean exit 0 is the bare atom `:normal`;
  # any other exit_status packs a nonzero exit code as `code << 8` and a
  # signal death as the bare signal number (:exec.status/1 decodes that).
  # A signal death is printed as "128 + signal number" (SIGKILL is 137), a
  # normal exit as the plain code (`"XT_EXIT 0"`, `"XT_EXIT 3"`).
  defp exit_status_of(:normal), do: 0

  defp exit_status_of({:exit_status, raw}) do
    case :exec.status(raw) do
      {:status, code} -> code
      {:signal, sig, _core_dumped} -> 128 + :exec.signal_to_int(sig)
    end
  end

  defp exit_status_of(other), do: inspect(other)

  # `{:ended, ...}`'s body: the status as XT_EXIT gives it, and the
  # signal's name when a signal ended the process (`"SIGSEGV"`), which the
  # status alone cannot tell from an exit code of 128 + n
  @doc false
  def ending(reason) do
    signal =
      case reason do
        {:exit_status, raw} ->
          case :exec.status(raw) do
            {:signal, sig, _core} when is_atom(sig) -> sig |> Atom.to_string() |> String.upcase()
            {:signal, sig, _core} -> "signal #{sig}"
            _ -> nil
          end

        _ ->
          nil
      end

    %{"status" => exit_status_of(reason), "signal" => signal}
  end
end
