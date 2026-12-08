Code.require_file("../book.exs", __DIR__)
Code.require_file("../scanner.exs", __DIR__)
Code.require_file("../project_env.exs", __DIR__)
Code.require_file("../repl/c/eval_template.exs", __DIR__)

defmodule XipeTotec.Scanner.C do
  @moduledoc """
  C's scan, read by clang: `begin/3` runs `clang -fsyntax-only -Xclang
  -ast-dump=json` once per C file (with the project's `compile_flags.txt`)
  and keeps what it found -- nothing is compiled
  ([D-c-adapter](../../document/verification/lib-repl-language-c.exs.md#d-c-adapter)).
  It needs `clang` on the project environment's `PATH`.

  **Modules**: a file's module is its path without `.c` (`src/calc`).
  Files under a hidden directory or `build/` are read for nothing
  (`skipped?/1`); headers are not scanned (their declarations are not
  definitions; a function defined in a header is not taken).

  **Definitions**: every function the file defines (a body, not a
  prototype). `anykey` is clang's spelling of its type (`int64_t (int64_t,
  int64_t)`, typedef names kept), the signature the call is made from;
  `shape` its parameter count. `visibility` `"private"` for a `static`
  function (not exported from the library), else `"public"`. `refusal`
  for a function the seam does not call: a parameter or return not taken
  by value (`Repl.C.EvalTemplate.signature/1`), and a constructor
  (`__attribute__((constructor))`), which the library runs as it is loaded
  -- before every row, since the seam loads it afresh for each. A file with
  a constructor is also told (the scan's `link_failures`).

  **Links**: every function a definition's body refers to (a call, or its
  address taken), by clang's resolution: a function of the same file, else
  the public one of that name in another file. Calls through a function
  pointer are not links. One public name defined in two files is one
  card each, and the link goes to the first file's; each file is told.
  """

  @behaviour XipeTotec.Scanner

  alias XipeTotec.{ProjectEnv, Scanner}
  alias XipeTotec.Repl.C.EvalTemplate

  @impl Scanner
  def begin(root, _language, opts) do
    env = Keyword.get(opts, :env, %{})
    files = opts |> Keyword.get(:files, []) |> Enum.reject(&skipped?/1)

    case ProjectEnv.find_executable("clang", env) do
      nil ->
        {:error, "no clang on the project environment's PATH (C is read by clang)"}

      clang ->
        cmd_env = Enum.map(env, fn {k, v} -> {k, if(v == false, do: nil, else: v)} end)
        flags = compile_flags(root)
        answer = Map.new(files, &{&1, read(clang, root, &1, flags, cmd_env)})
        {:ok, %{files: answer, collisions: collisions(answer)}}
    end
  end

  @impl Scanner
  def describe(_ctx), do: "clang's AST (-ast-dump=json)"

  @impl Scanner
  def finish(_ctx), do: :ok

  @doc "Whether a C file is left out of the library and the scan (under a hidden directory or `build/`)."
  @spec skipped?(String.t()) :: boolean()
  def skipped?(path), do: path |> Path.split() |> Enum.drop(-1) |> Enum.any?(&(&1 == "build" or String.starts_with?(&1, ".")))

  @doc "The project's own clang flags: `compile_flags.txt` at `root`, one a line (none without the file)."
  @spec compile_flags(String.t()) :: [String.t()]
  def compile_flags(root) do
    case File.read(Path.join(root, "compile_flags.txt")) do
      {:ok, text} -> text |> String.split("\n") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
      _ -> []
    end
  end

  @doc "A file's module: its path without `.c`."
  @spec module_name(String.t()) :: String.t()
  def module_name(path), do: String.replace_suffix(path, ".c", "")

  # one file read by clang: %{defs: [...]} or %{error: text}
  defp read(clang, root, path, flags, env) do
    err = Path.join(System.tmp_dir!(), "xipe_totec_c_scan_#{System.unique_integer([:positive])}.err")

    try do
      args = ["-c", ~s|exec "$0" "$@" 2> "$XT_ERR"|, clang, "-fsyntax-only", "-fno-color-diagnostics", "-Wno-unused-command-line-argument"] ++
          flags ++ ["-Xclang", "-ast-dump=json", path]

      {out, status} = System.cmd("sh", args, cd: Path.expand(root), env: [{"XT_ERR", err} | env])
      source = File.read!(Path.join(root, path))

      case {status, JSON.decode(out)} do
        {0, {:ok, ast}} -> %{defs: definitions(ast, source)}
        _ -> %{error: first_error(File.read(err), status)}
      end
    after
      File.rm(err)
    end
  end

  defp first_error({:ok, text}, status) do
    text |> String.split("\n") |> Enum.find(&(&1 =~ ~r/error:/)) |> Kernel.||("clang exited #{status}") |> String.trim()
  end

  defp first_error(_, status), do: "clang exited #{status}"

  @doc """
  The functions an AST (clang's JSON, of the file `source`) defines in the
  file itself: `%{name:, type:, static:, constructor:, span:, body_hash:,
  calls:}`.
  """
  @spec definitions(map(), String.t()) :: [map()]
  def definitions(%{"inner" => inner}, source) do
    for %{"kind" => "FunctionDecl"} = d <- inner,
        own?(d),
        body = Enum.find(d["inner"] || [], &(&1["kind"] == "CompoundStmt")),
        body != nil,
        {from, to} = extent(d),
        from != nil and to != nil do
      text = binary_part(source, from, to - from)

      %{
        name: d["name"],
        type: get_in(d, ["type", "qualType"]),
        static: d["storageClass"] == "static",
        constructor: Enum.any?(d["inner"] || [], &(&1["kind"] == "ConstructorAttr")),
        span: line_of(source, from),
        body_hash: :crypto.hash(:sha256, String.trim(text)) |> Base.encode16(case: :lower),
        calls: body |> refs() |> Enum.uniq()
      }
    end
  end

  def definitions(_, _), do: []

  # written in the file itself, not in a header it includes
  defp own?(%{"loc" => loc}), do: not Map.has_key?(loc, "includedFrom") and not Map.has_key?(loc["expansionLoc"] || %{}, "includedFrom")
  defp own?(_), do: false

  # byte offsets of the definition's text: from its first token to the end of its last
  defp extent(%{"range" => %{"begin" => b, "end" => e}}) do
    case {place(b), place(e)} do
      {%{"offset" => from}, %{"offset" => last, "tokLen" => len}} -> {from, last + len}
      _ -> {nil, nil}
    end
  end

  defp extent(_), do: {nil, nil}

  defp place(%{"expansionLoc" => loc}), do: loc
  defp place(loc), do: loc

  defp line_of(source, offset), do: (source |> binary_part(0, offset) |> :binary.matches("\n") |> length()) + 1

  # the functions a body refers to
  defp refs(%{"kind" => "DeclRefExpr", "referencedDecl" => %{"kind" => "FunctionDecl", "name" => name}}), do: [name]
  defp refs(%{"inner" => inner}) when is_list(inner), do: Enum.flat_map(inner, &refs/1)
  defp refs(_), do: []

  # a public name defined in more than one file: told in each, the link goes to the first
  defp collisions(answer) do
    answer
    |> Enum.flat_map(fn
      {path, %{defs: defs}} -> for d <- defs, not d.static, do: {d.name, path}
      _ -> []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.filter(fn {_, paths} -> length(paths) > 1 end)
    |> Map.new(fn {name, paths} -> {name, Enum.sort(paths)} end)
  end

  @impl Scanner
  def scan_defs(book, sheet_id, file) do
    keep = [:module, :name, :anykey, :shape, :refusal, :visibility, :span, :body_hash]
    Scanner.put_defs(book, sheet_id, Enum.map(defs(file), &Map.take(&1, keep)))
  end

  @impl Scanner
  def scan_links_report(book, node_ids, %{path: path, ctx: ctx} = file) do
    defs = defs(file)
    own = for d <- defs, id = node_ids[{d.module, d.name, d.anykey}], do: {d, id}
    local = Map.new(defs, &{&1.name, &1})

    links =
      for {d, caller} <- own,
          name <- d.calls,
          key = resolve(name, local, ctx),
          key != nil,
          ref = Scanner.node_for(book, node_ids, key),
          ref != nil and ref != caller,
          uniq: true,
          do: %{node: caller, ref: ref}

    module = module_name(path)

    reports =
      for(d <- defs, d.constructor, do: %{module: module, reason: "#{d.name} is a constructor: the library runs it as it is loaded, before every row"}) ++
        for {name, [first | _] = paths} <- ctx.collisions, path in paths do
          %{module: module, reason: "#{name} is defined in more than one file (#{Enum.join(paths, ", ")}): links go to #{first}'s"}
        end

    {Scanner.put_links(book, links, Enum.map(own, &elem(&1, 1))), reports}
  end

  # a name of the file itself, else the first file's public one
  defp resolve(name, local, ctx) do
    case local do
      %{^name => d} ->
        {d.module, d.name, d.anykey}

      _ ->
        Enum.find_value(Enum.sort(ctx.files), fn
          {path, %{defs: defs}} -> Enum.find_value(defs, &(&1.name == name and not &1.static and {module_name(path), name, &1.type}))
          _ -> nil
        end)
    end
  end

  @doc """
  The definitions `begin/3`'s answer holds for `file`, as nodes
  (`%{module:, name:, anykey:, shape:, refusal:, visibility:, span:,
  body_hash:, calls:, constructor:}`). Raises with clang's first error for
  a file that does not compile (the scan's `scan_failed`).
  """
  @spec defs(map()) :: [map()]
  def defs(%{path: path, ctx: ctx}) do
    if skipped?(path) do
      []
    else
      case ctx.files[path] do
        nil -> raise "not read by clang"
        %{error: error} -> raise error
        %{defs: defs} -> defs |> Enum.uniq_by(& &1.name) |> Enum.map(&node(&1, module_name(path)))
      end
    end
  end

  defp node(d, module) do
    refusal =
      cond do
        d.constructor -> "a constructor: the library runs it as it is loaded, before every row"
        true ->
          case EvalTemplate.signature(d.type) do
            {:error, why} -> why
            _ -> nil
          end
      end

    %{
      module: module,
      name: d.name,
      anykey: d.type,
      shape: [params(d.type)],
      refusal: refusal,
      visibility: if(d.static, do: "private", else: "public"),
      span: d.span,
      body_hash: d.body_hash,
      calls: d.calls,
      constructor: d.constructor
    }
  end

  # the parameter count of a function type (`int (void)` has none)
  defp params(type) do
    case Regex.run(~r/\((.*)\)\s*\z/s, type || "") do
      [_, inner] -> if String.trim(inner) in ["", "void"], do: 0, else: length(String.split(inner, ","))
      _ -> 0
    end
  end
end
