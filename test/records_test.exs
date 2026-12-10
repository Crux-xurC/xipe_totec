ExUnit.start()
# see test/run.sh
System.put_env("XIPE_TOTEC_LSP", "off")

Code.require_file(Path.expand("../lib/home.exs", __DIR__))
Code.require_file(Path.expand("../lib/records.exs", __DIR__))
Code.require_file(Path.expand("../lib/repl/source_sanitize.exs", __DIR__))

# D-eval-record: what a recorded pass left behind, listed and taken away
defmodule RecordsTest do
  use ExUnit.Case, async: true

  alias XipeTotec.Records

  setup do
    n = System.unique_integer([:positive])
    dir = Path.join(System.tmp_dir!(), "xt_records_test_#{n}")
    kept = Path.join(System.tmp_dir!(), "xipe_totec_test_kept_#{n}")
    File.mkdir_p!(dir)
    File.mkdir_p!(kept)
    File.write!(Path.join(kept, "boot.ex"), "12345")
    on_exit(fn -> File.rm_rf!(dir); File.rm_rf!(kept) end)
    %{dir: dir, kept: kept, n: n}
  end

  defp write_record(dir, id, kept) do
    lines = [
      %{"type" => "pass", "format" => 1, "pass" => "P", "language" => "fake", "project" => "/p", "kept" => kept, "started_at" => "2026-12-08T00:00:00Z"},
      %{"type" => "entry", "call" => "c1"},
      %{"type" => "launch", "session" => 1},
      %{"type" => "exit", "session" => 1, "status" => 139, "signal" => "SIGSEGV"},
      %{"type" => "interrupt", "session" => 1},
      %{"type" => "kill", "session" => 1},
      %{"type" => "result", "call" => "c1", "outcome" => "ok"},
      %{"type" => "result", "call" => "c2", "outcome" => "error"},
      %{"type" => "result", "call" => "c3", "outcome" => "aborted"},
      %{"type" => "end"}
    ]

    File.write!(Path.join(dir, id <> ".jsonl"), Enum.map(lines, &[JSON.encode!(&1), "\n"]))
  end

  # a process started with the mark, which left its starter's process group
  defp marked_sleep(id, duration) do
    {:ok, _, ospid} = start_marked(id, duration)
    ospid
  end

  defp start_marked(id, duration) do
    {:ok, _} = Application.ensure_all_started(:erlexec)
    script = "setsid sleep #{duration} & wait"
    # :stdout: without it the shell does not get to start its child
    :exec.run([~c"/bin/sh", ~c"-c", String.to_charlist(script)], [:stdout, {:env, [{"XIPE_TOTEC_RECORD", id}]}, {:group, 0}])
  end

  defp sleeping(duration) do
    {out, _} = System.cmd("ps", ["-eo", "pid=,args="])
    for line <- String.split(out, "\n", trim: true), [pid, "sleep", ^duration] <- [String.split(line)], do: String.to_integer(pid)
  end

  test "list: results, the REPL that died by itself, kept directories, marked processes running", %{dir: dir, kept: kept, n: n} do
    id = "P_fake_#{n}"
    write_record(dir, id, [kept])
    duration = "#{2_000_000 + n}.5"
    marked_sleep(id, duration)
    Process.sleep(300)
    on_exit(fn -> for p <- sleeping(duration), do: System.cmd("kill", ["-KILL", "#{p}"]) end)

    assert [r] = Records.list(dir)
    assert %{"id" => ^id, "pass" => "P", "language" => "fake", "complete" => true} = r
    assert r["results"] == %{"ok" => 1, "error" => 1, "aborted" => 1}
    assert r["died"] == [%{"session" => 1, "status" => 139, "signal" => "SIGSEGV"}]
    assert r["kept"] == [%{"path" => kept, "bytes" => 5}]
    running = Enum.map(r["running"], & &1["pid"])
    assert Enum.all?(sleeping(duration), &(&1 in running))
    assert Enum.any?(r["running"], &(&1["args"] == "sleep #{duration}"))
  end

  test "discard: ends the marked processes, removes the kept xipe_totec_ directories, and the record", %{dir: dir, kept: kept, n: n} do
    id = "P_fake_#{n}"
    other = Path.join(System.tmp_dir!(), "not_ours_#{n}")
    File.mkdir_p!(other)
    on_exit(fn -> File.rm_rf!(other) end)
    write_record(dir, id, [kept, "/etc", other, "xipe_totec_relative"])
    duration = "#{3_000_000 + n}.5"
    marked_sleep(id, duration)
    Process.sleep(300)
    assert sleeping(duration) != []

    assert [%{"id" => ^id, "killed" => killed, "removed" => [^kept]}] = Records.discard([id], dir)
    assert killed != []
    Process.sleep(300)
    assert sleeping(duration) == []
    refute File.exists?(kept)
    assert File.exists?("/etc") and File.exists?(other)
    refute File.exists?(Path.join(dir, id <> ".jsonl"))
  end

  test "a recorded pass's temporary directories are made in the record's work directory, and only while it is set", %{dir: dir, n: n} do
    src = Path.join(System.tmp_dir!(), "xt_src_#{n}")
    File.mkdir_p!(src)
    File.write!(Path.join(src, "a.ex"), "defmodule A do\n  def f, do: 1\nend\n")
    on_exit(fn -> File.rm_rf!(src) end)
    work = Path.join(dir, "P_elixir.work")

    {tmp, _} = XipeTotec.Repl.TempRoot.within(work, fn -> XipeTotec.Repl.SourceSanitize.sanitize(src, ["a.ex"]) end)
    assert Path.dirname(tmp) == work
    assert String.starts_with?(Path.basename(tmp), "xipe_totec_")

    {tmp2, _} = XipeTotec.Repl.SourceSanitize.sanitize(src, ["a.ex"])
    on_exit(fn -> File.rm_rf!(tmp2) end)
    assert Path.dirname(tmp2) == Path.expand(System.tmp_dir!())

    # discard takes the work directory with the record
    write_record(dir, "P_elixir", [tmp])
    assert [%{"removed" => [^tmp, ^work]}] = XipeTotec.Records.discard(["P_elixir"], dir)
    refute File.exists?(work)
  end

  test "discard: an unknown id, and a name that is not a plain id, are reported, nothing else is touched", %{dir: dir, kept: kept, n: n} do
    write_record(dir, "P_fake_#{n}", [kept])
    assert Records.discard(["nope", "../x"], dir) == [%{"id" => "nope", "unknown" => true}, %{"id" => "../x", "unknown" => true}]
    assert File.exists?(kept)
  end

  test "discard all, and a process whose mark is another record's is left alone", %{dir: dir, kept: kept, n: n} do
    write_record(dir, "A_#{n}", [kept])
    write_record(dir, "B_#{n}", [])
    other = "#{4_000_000 + n}.5"
    marked_sleep("C_#{n}", other)
    Process.sleep(300)
    on_exit(fn -> for p <- sleeping(other), do: System.cmd("kill", ["-KILL", "#{p}"]) end)

    assert length(Records.discard(:all, dir)) == 2
    assert Records.list(dir) == []
    assert sleeping(other) != []
  end
end
