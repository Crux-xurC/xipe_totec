defmodule XipeTotec.Repl.TempRoot do
  @moduledoc """
  Where a language's `launch_opts` (and scripts-mode's `SourceSanitize`)
  makes the temporary directory its REPL is started from: the system temp
  directory, or -- while `Runner` prepares a recorded pass (D-eval-record)
  -- the record's own work directory, `<records>/<record id>.work/`, which
  outlives the process (under `nix develop` the system temp is the shell's
  and goes with it) and is taken away with the record.

  Set for the calling process only (`within/2`): the languages of one
  request are prepared side by side, each in its own process.
  """

  @key :xipe_totec_temp_root

  @doc "The directory to make temporary directories in, for this process."
  @spec dir() :: Path.t()
  def dir, do: Process.get(@key) || System.tmp_dir!()

  @doc "Runs `fun` with `dir/0` being `root` (made first); `nil`: unchanged."
  def within(nil, fun), do: fun.()

  def within(root, fun) do
    File.mkdir_p!(root)
    previous = Process.put(@key, root)

    try do
      fun.()
    after
      if previous, do: Process.put(@key, previous), else: Process.delete(@key)
    end
  end
end
