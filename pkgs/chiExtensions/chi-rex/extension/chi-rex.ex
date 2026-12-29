defmodule Chi.Ext.ChiRex do
  @moduledoc """
  Rex session context, pane labels, and visible command runners.

  All of it begins when a terminal says in which pane it is (`chi-rex.tui.ex`): outside of Rex, and without the terminal UI, there are no tools and no commands. Commands and tools work in the pane of the terminal that has asked.
  """

  use Chi.Extension, api: "1.0"

  alias Chi.Job

  # (what Nix has put here)
  @session_naming "@sessionNaming@" != "false"
  @directions ~w(below right left above)
  @diff ~S(if jj root >/dev/null 2>&1; then exec jj --no-pager diff "$@"; else exec git --no-pager diff "$@"; fi)
  @runner ~S"""
  trap : INT
  status() {
    msg=$(printf %s "$2" | tr '\n\t' '  ' | cut -c1-200 | base64 | tr -d '\n')
    printf '\033]7501;state=%s:app=chi-run:msg=%s\033\\' "$1" "$msg"
  }
  printf '\033[2m$ %s\033[0m\n' "$1"
  status working "$1"
  bash -c "$1"
  rc=$?
  if [ "$rc" -eq 0 ]; then status done "$1"; else status error "exit $rc: $1"; fi
  printf '\n\033[2m[exit %s]\033[0m\n' "$rc"
  exit "$rc"
  """

  @impl Chi.Extension
  def settings do
    [
      session_naming: [
        type: :boolean,
        default: @session_naming,
        description: "Rex asks the model to name the session"
      ]
    ]
  end

  # `panes`: of the terminals, by their id; `pane`: the last one, for a run that no terminal has begun.
  # `context`: what Rex says to the model. `model_name`: the name that the model has given.
  # `runs`: commands of the model; `watched`: those whose end is reported.
  @impl Chi.Extension
  def init(_ctx) do
    state = %{
      panes: %{},
      pane: nil,
      context: nil,
      model_name: nil,
      runs: %{},
      next: 1,
      watched: MapSet.new()
    }

    {:ok, state,
     [
       transform(:before_agent_start, &sections/3),
       on(:session_info_changed, &renamed/3)
     ]}
  end

  # -- a terminal says where it is ----------------------------------------------------

  # The user's first message waits for the answer, and so for what Rex says.
  @impl Chi.Extension
  def handle_request(%{"pane" => pane}, ctx, state) do
    offers = if state.panes == %{}, do: tools() ++ commands(), else: []
    name = readable_name(ctx.session.name)
    state = %{state | panes: Map.put(state.panes, ctx.client.id, pane), pane: pane}

    {:reply, {:job, &ask_context(&1, pane)}, state,
     offers ++ if(name != "", do: label(state, name), else: [])}
  end

  def handle_request({:context, text}, _ctx, state),
    do: {:reply, :ok, %{state | context: if(text != "", do: text)}}

  # -- the model's tools ask ----------------------------------------------------------

  def handle_request({:name, name}, ctx, state) do
    name = readable_name(name)
    current = ctx.session.name

    cond do
      name == "" ->
        {:reply, {:error, "Use a readable name, not an empty name or ID."}, state}

      readable_name(current) != "" and current != state.model_name ->
        {:reply, {:error, "Not renamed: the user already named this session."}, state}

      true ->
        {:reply, {:ok, "Session named #{name}."}, %{state | model_name: name},
         [set_session_name(name)]}
    end
  end

  def handle_request({:add, block, pane, command}, _ctx, state) do
    id = "run-#{state.next}"
    run = %{id: id, pane: pane, command: command, block: block}
    {:reply, run, %{state | next: state.next + 1, runs: Map.put(state.runs, id, run)}}
  end

  def handle_request(:runs, ctx, state), do: {:reply, {pane(ctx, state), state.runs}, state}

  def handle_request({:forget, id}, _ctx, state) do
    {:reply, :ok,
     %{state | runs: Map.delete(state.runs, id), watched: MapSet.delete(state.watched, id)}}
  end

  def handle_request({:watch, run}, _ctx, state) do
    if run.id in state.watched,
      do: {:reply, :ok, state},
      else:
        {:reply, :ok, %{state | watched: MapSet.put(state.watched, run.id)},
         [job(&watch(&1, run))]}
  end

  def handle_request({:unwatch, run}, _ctx, state),
    do: {:reply, :ok, %{state | watched: MapSet.delete(state.watched, run.id)}}

  # The end of a command that was still running when its tool had answered. (130: it was stopped with Ctrl+C.)
  def handle_request({:ended, run, code, output}, ctx, state) do
    actions =
      if run.id in state.watched and is_integer(code) and code != 130,
        do: ended(run, code, output, ctx.busy?),
        else: []

    {:reply, :ok, %{state | watched: MapSet.delete(state.watched, run.id)}, actions}
  end

  defp ended(run, code, output, busy?) do
    message = "#{run.id} (#{run.command}) exited with status #{code}."
    text = message <> "\n\n" <> tail(output, 30)

    if busy?,
      do: [send_message("chi-rex-run", text, wake: true, deliver: :steer)],
      else:
        if(code != 0, do: [notify(message, level: :warning)], else: []) ++
          [send_message("chi-rex-run", text)]
  end

  # -- what Rex says to the model -----------------------------------------------------

  # (the session's own `REX_BLOCK` may be that of another terminal)
  defp ask_context(job, pane) do
    naming = Job.ctx(job).settings.session_naming
    command = ["rex", "__internal", "session-start", "--agent", "chi"]
    arguments = ["REX_BLOCK=#{pane}" | command] ++ ["--feature-session-naming=#{naming}"]

    case Job.exec(job, "env", arguments, timeout_ms: 5000) do
      {:ok, %{code: 0, stdout: text}} -> Job.call(job, {:context, String.trim(text)})
      _ -> :ok
    end
  end

  @doc false
  def sections(_event, _ctx, state),
    do: {:reply, {:ok, %{sections: %{"rex" => state.context}}}, state}

  # -- labels of the panes --------------------------------------------------------------

  @doc false
  def renamed(%{name: name}, _ctx, state),
    do: {:noreply, state, label(state, readable_name(name))}

  def readable_name(name) do
    name = String.trim(name || "")

    if name =~ ~r/^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i,
      do: "",
      else: String.slice(name, 0, 128)
  end

  # (with a key, so that the last name stays)
  defp label(state, name), do: [job(&set_labels(&1, state.panes, name), key: "label")]

  defp set_labels(job, panes, name) do
    for pane <- panes |> Map.values() |> Enum.uniq() do
      data = JSON.encode!(%{block_id: pane, label: name})
      rex(job, ["api", "call", "-s", pane, "session.set_block_label", data], 5000)
    end

    []
  end

  @impl Chi.Extension
  def terminate(:end, ctx, state),
    do: if(readable_name(ctx.session.name) != "", do: label(state, ""), else: [])

  def terminate(_reload, _ctx, _state), do: []

  # -- commands -------------------------------------------------------------------------

  defp commands do
    [
      command("rex-diff", "Open a jj or Git diff in a Rex tab; arguments go to diff",
        run: &diff/3,
        argument_hint: "[args]"
      ),
      command("rex-shell", "Open a shell beside this Chi pane (below, right, left, above)",
        run: &shell/3,
        complete: fn _typed, _job -> @directions end
      )
    ]
  end

  @doc false
  def diff(args, ctx, state) do
    pane = pane(ctx, state)

    argv =
      ["window", "new", "-s", pane, "Diff", "-c", ctx.cwd, "--keep-open", "--json", "--"] ++
        ["sh", "-c", @diff, "sh" | String.split(args)]

    {:reply, {:job, &run_command(&1, argv)}, state}
  end

  @doc false
  def shell(args, ctx, state) do
    case shell_args(pane(ctx, state), ctx.cwd, args) do
      {:ok, argv} -> {:reply, {:job, &run_command(&1, argv)}, state}
      {:error, message} -> {:noreply, state, [notify(message, level: :warning)]}
    end
  end

  def shell_args(pane, cwd, args) do
    case String.trim(args) do
      dir when dir in ["" | @directions] ->
        dir = if dir == "", do: "below", else: dir
        {:ok, ["split", "-s", pane, "-b", pane, "--split=#{dir}", "-c", cwd, "--json"]}

      _ ->
        {:error, "Use /rex-shell [below|right|left|above]"}
    end
  end

  defp run_command(job, argv) do
    case rex(job, argv) do
      {:ok, _} -> []
      {:error, message} -> [notify("Rex: #{message}", level: :error)]
    end
  end

  # Of the terminal that has asked.
  defp pane(ctx, state), do: Map.get(state.panes, ctx.client && ctx.client.id, state.pane)

  # -- tools ------------------------------------------------------------------------------

  defp tools do
    [
      sequential(
        "set_session_name",
        "Name the Chi session and its Rex pane after the task. Never replaces a user-set name.",
        %{"name" => %{"type" => "string"}},
        ["name"],
        fn args, job -> Job.call(job, {:name, args["name"]}) end
      ),
      sequential(
        "run_in_pane",
        "Run a user-requested visible command or long-lived server in a Rex pane. Use wait=false for servers. Don't use for ordinary builds or tests.",
        %{
          "command" => %{"type" => "string"},
          "cwd" => %{"type" => "string"},
          "wait" => %{"type" => "boolean"},
          "timeout_seconds" => seconds()
        },
        ["command"],
        &run_in_pane/2
      ),
      sequential(
        "check_pane",
        "Read, wait for, or stop a run_in_pane command. Stop sends Ctrl+C and closes the pane only after it exits.",
        %{
          "run" => %{"type" => "string"},
          "action" => %{"enum" => ~w(read wait stop)},
          "timeout_seconds" => seconds()
        },
        ["run"],
        &check_pane/2
      )
    ]
  end

  defp seconds, do: %{"type" => "integer", "minimum" => 1, "maximum" => 3600}

  defp sequential(name, description, properties, required, run) do
    tool(
      name: name,
      description: description,
      sequential: true,
      parameters: %{"type" => "object", "properties" => properties, "required" => required},
      run: run
    )
  end

  @doc false
  def run_in_pane(args, job) do
    {block, runs} = Job.call(job, :runs)
    for {_id, run} <- runs, is_integer(exit_status(job, run)), do: forget(job, run)
    columns = block_json(job, block, block, "size")["columns"]
    direction = if is_integer(columns) and columns >= 160, do: "right", else: "below"

    argv =
      ["split", "-s", block, "-b", block, "--split=#{direction}", "--ratio", "40"] ++
        ["-c", Path.expand(args["cwd"] || job.cwd, job.cwd), "--label", "Chi run"] ++
        [
          "--focus=false",
          "--keep-open",
          "--json",
          "--",
          "sh",
          "-c",
          @runner,
          "sh",
          args["command"]
        ]

    with {:ok, response} <- split(job, argv),
         %{"block_ids" => [pane | _]} when is_binary(pane) <- decode(response) do
      run = Job.call(job, {:add, block, pane, args["command"]})

      Job.on_abort(job, fn job ->
        interrupt(job, run)
        :ok
      end)

      code =
        if args["wait"] != false,
          do: wait_for(job, run, args["timeout_seconds"] || 600),
          else: exit_status(job, run)

      if is_nil(code), do: Job.call(job, {:watch, run})

      if Job.aborted?(job),
        do:
          {:error,
           "#{run.id} was interrupted: Ctrl+C sent. Its pane is still open; use check_pane."},
        else: report(job, run, code)
    else
      {:error, _} = error -> error
      _ -> {:error, "Rex didn't return a pane ID. Check your tabs before retrying."}
    end
  end

  # Stopped halfway, `rex` would leave a pane that nobody knows. So another job asks it, which Escape does not reach.
  defp split(job, argv) do
    tool = self()

    beside = fn beside ->
      send(tool, {:split, rex(beside, argv)})
      []
    end

    with false <- Job.aborted?(job), {:ok, _} <- Job.act(job, job(beside)) do
      receive do
        {:split, result} -> result
      after
        15_000 -> {:error, "Rex didn't answer. Check your tabs before retrying."}
      end
    else
      _aborted -> {:error, "aborted"}
    end
  end

  @doc false
  def check_pane(args, job) do
    {_, runs} = Job.call(job, :runs)

    case {runs[args["run"]], args["action"]} do
      {nil, _} ->
        {:error, "Unknown run #{args["run"]}."}

      {run, "stop"} ->
        stop(job, run)

      {run, "wait"} ->
        report(job, run, wait_for(job, run, args["timeout_seconds"] || 600))

      {run, _} ->
        report(job, run, exit_status(job, run))
    end
  end

  # (its end is reported here, and not by its watch as well)
  defp stop(job, run) do
    Job.call(job, {:unwatch, run})

    with {:ok, _} <- interrupt(job, run),
         code when is_integer(code) <- wait_for(job, run, 10) do
      result = report(job, run, code)
      forget(job, run)
      result
    else
      failed ->
        Job.call(job, {:watch, run})

        if is_nil(failed),
          do: {:ok, "Sent Ctrl+C; the command hasn't exited, so its pane was kept."},
          else: failed
    end
  end

  defp watch(job, run) do
    code = wait_for(job, run, 3600)
    output = if is_integer(code) and code != 130, do: capture(job, run), else: ""
    Job.call(job, {:ended, run, code, output})
    []
  end

  defp interrupt(job, run),
    do: rex(job, ["send-key", "-s", run.block, "-b", run.pane, "ctrl+c"])

  defp forget(job, run) do
    with {:ok, _} <- rex(job, ["block", "close", "-s", run.block, run.pane]),
         do: Job.call(job, {:forget, run.id})
  end

  defp wait_for(job, run, seconds) do
    argv = ["wait", "-s", run.block, run.pane, "--for", "#{seconds}s", "--json"]
    options = [timeout_ms: (seconds + 3) * 1000, max_bytes: 128 * 1024]

    code =
      case Job.exec(job, "rex", argv, options) do
        {:ok, %{stdout: output}} -> exit_code(decode(output))
        _ -> nil
      end

    code || exit_status(job, run)
  end

  def exit_code(code) when is_integer(code), do: code
  def exit_code(%{"exit_code" => code}) when is_integer(code), do: code
  def exit_code(%{"code" => code}) when is_integer(code), do: code
  def exit_code(%{"payload" => data}), do: exit_code(data)
  def exit_code(_), do: nil

  defp exit_status(job, run),
    do: exit_code(block_json(job, run.block, run.pane, "process")["last_exit"])

  defp block_json(job, block, pane, method) do
    case rex(job, ["block", "call", "-s", block, "-b", pane, method]) do
      {:ok, output} -> decode(output)
      _ -> %{}
    end
  end

  defp report(job, run, code) do
    head =
      if is_integer(code),
        do: "#{run.id} exited with status #{code}.",
        else: "#{run.id} has no exit status yet; use check_pane."

    {:ok, head <> "\n\n" <> capture(job, run)}
  end

  defp capture(job, run) do
    case rex(job, ["capture", "-s", run.block, "-b", run.pane, "--trim", "--unwrap"], 15_000) do
      {:ok, output} -> tail(output, 400)
      {:error, error} -> "(Couldn't capture pane: #{error})"
    end
  end

  def tail(text, lines) do
    text = text |> String.split("\n") |> Enum.take(-lines) |> Enum.join("\n")
    String.slice(text, max(0, String.length(text) - 30_000), 30_000)
  end

  defp rex(job, args, timeout \\ 10_000) do
    case Job.exec(job, "rex", args, timeout_ms: timeout, max_bytes: 2 * 1024 * 1024) do
      {:ok, %{code: 0, stdout: output}} ->
        {:ok, output}

      {:ok, %{stderr: stderr, stdout: stdout, code: code}} ->
        error = Enum.find([stderr, stdout], "command exited #{code}", &(String.trim(&1) != ""))
        {:error, error |> String.trim() |> String.slice(0, 600)}

      {:error, reason} ->
        {:error, to_string(reason)}
    end
  end

  defp decode(output) do
    case JSON.decode(output) do
      {:ok, object} when is_map(object) -> object
      _ -> %{}
    end
  end
end
