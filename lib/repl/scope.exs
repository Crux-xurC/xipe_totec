defmodule XipeTotec.Repl.Scope do
  @moduledoc """
  A REPL's own cgroup: a transient systemd scope of the user's instance
  (`systemd-run --user --scope`), D-repl-scope. Every process the REPL
  starts stays in it wherever it goes -- out of the process group
  (`setsid`), double-forked into a daemon, with its environment cleared --
  so ending the scope ends all of them, which ending the process group
  cannot (nothing tells which process left the group).

  `systemd-run --scope` registers itself in the scope and then executes
  the command in place: the REPL keeps the pid erlexec started, its
  environment and working directory, and its death is seen as before
  (the signal included).

  Used when `available?/0`: `systemd-run` is found and a probe scope starts
  (once per BEAM). Otherwise -- no systemd user instance (a container, a
  machine without systemd, a session without its bus), or
  `XIPE_TOTEC_SCOPE=off` -- the REPL runs as before, in its process group
  only. Linux only (cgroups).
  """

  @probe_key {__MODULE__, :available}

  @doc "Whether REPLs are started in scopes (probed once, then remembered)."
  @spec available?() :: boolean()
  def available? do
    if System.get_env("XIPE_TOTEC_SCOPE") == "off" do
      false
    else
      case :persistent_term.get(@probe_key, :unknown) do
        :unknown ->
          result = probe()
          :persistent_term.put(@probe_key, result)
          result

        known ->
          known
      end
    end
  end

  defp probe do
    with run when is_binary(run) <- System.find_executable("systemd-run"),
         true <- is_binary(System.find_executable("systemctl")),
         true <- is_binary(System.find_executable("true")) do
      {_, status} = System.cmd(run, prefix(run, new_name()) ++ [System.find_executable("true")], stderr_to_stdout: true)
      status == 0
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  @doc "A new scope's unit name (unique on this machine)."
  @spec new_name() :: String.t()
  def new_name, do: "xipe-totec-#{System.pid()}-#{System.unique_integer([:positive])}.scope"

  @doc """
  `argv` started inside the scope `name`. `--expand-environment=no`:
  systemd-run would otherwise read `$NAME` (and `$$`) in the command as
  its own variables -- an argument must reach the REPL as written.
  """
  @spec wrap([String.t()], String.t()) :: [String.t()]
  def wrap(argv, name), do: prefix(System.find_executable("systemd-run"), name) ++ argv

  defp prefix(run, name),
    do: [run, "--user", "--scope", "--quiet", "--collect", "--expand-environment=no", "--unit=" <> name, "--"]

  @doc """
  The processes in the scope now: `[%{"pid", "args"}]` (`[]` when the
  scope is gone, i.e. nothing is left in it).
  """
  @spec processes(String.t()) :: [map()]
  def processes(name) do
    with {path, 0} <- System.cmd("systemctl", ["--user", "show", "-p", "ControlGroup", "--value", name], stderr_to_stdout: true),
         path when path != "" <- String.trim(path),
         {:ok, procs} <- File.read("/sys/fs/cgroup" <> path <> "/cgroup.procs") do
      for pid <- String.split(procs, "\n", trim: true), do: %{"pid" => String.to_integer(pid), "args" => args(pid)}
    else
      _ -> []
    end
  end

  defp args(pid) do
    case File.read("/proc/#{pid}/cmdline") do
      {:ok, text} -> text |> String.split(<<0>>, trim: true) |> Enum.join(" ")
      _ -> nil
    end
  end

  @doc "Ends every process in the scope (SIGKILL). A scope already gone is fine."
  @spec stop(String.t()) :: :ok
  def stop(name) do
    System.cmd("systemctl", ["--user", "kill", "--signal=KILL", name], stderr_to_stdout: true)
    :ok
  end
end
