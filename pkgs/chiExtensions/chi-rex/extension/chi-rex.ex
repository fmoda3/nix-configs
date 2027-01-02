defmodule Chi.Ext.ChiRex do
  @moduledoc """
  Rex session context, pane labels, and visible command runners.

  All of it begins when a terminal says in which pane it is (`chi-rex.tui.ex`): outside of Rex, and without the terminal UI, there are no tools and no commands. Commands and tools work in the pane of the terminal that has asked; when that is not in Rex, in the pane that came last of those still there.

  Terminals come and go while the session goes on. What has begun then stays, so that the model's tools and its system prompt are the same as before (another list costs the provider's prompt cache): without a terminal in Rex the tools say so.
  """

  use Chi.Extension, api: "1.0"

  alias Chi.{Job, Session}

  # (what Nix has put here)
  @session_naming "@sessionNaming@" != "false"
  @no_window "No Rex window is attached to this session now."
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

  # `said`: `{terminal, pane}`, as each terminal has said it, the last one first. Those that have left stay in it: who is there is
  # asked when it matters (`here/2`), so it does not matter whether a terminal's word or the news of it comes first.
  # `labels`: the labels that this session has given to panes; "" until that one is cleared.
  # `context`: what Rex says to the model. `model_name`: the name that the model has given.
  # `runs`: commands of the model, each in a pane of its own, which stays when the terminal that has begun it leaves; `watched`: those whose end is reported.
  @impl Chi.Extension
  def init(_ctx) do
    state = %{
      said: [],
      labels: %{},
      context: nil,
      model_name: nil,
      runs: %{},
      next: 1,
      watched: MapSet.new()
    }

    {:ok, state,
     [
       transform(:before_agent_start, &sections/3),
       on(:session_info_changed, &look_again/3),
       on(:clients_change, &look_again/3)
     ]}
  end

  # -- a terminal says where it is ----------------------------------------------------

  # The user's first message waits for the answer, and so for what Rex says.
  @impl Chi.Extension
  def handle_request(%{"pane" => pane}, ctx, state) do
    offers = if state.said == [], do: tools() ++ commands(), else: []
    answer = if state.context, do: :ok, else: {:job, &ask_context(&1, pane)}
    said = [{ctx.client.id, pane} | List.keydelete(state.said, ctx.client.id, 0)]
    {state, labels} = label(ctx, %{state | said: said})
    {:reply, answer, state, offers ++ labels}
  end

  # (the first text stays: a change of the system prompt costs the prompt cache)
  def handle_request({:context, text}, _ctx, state),
    do: {:reply, :ok, %{state | context: state.context || if(text != "", do: text)}}

  # (a terminal may have come into the pane meanwhile)
  def handle_request({:cleared, pane}, _ctx, state) do
    labels = if state.labels[pane] == "", do: Map.delete(state.labels, pane), else: state.labels
    {:reply, :ok, %{state | labels: labels}}
  end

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

  def handle_request({:add, pane, command}, _ctx, state) do
    id = "run-#{state.next}"
    run = %{id: id, pane: pane, command: command}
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
        {:reply, :ok, %{state | watched: MapSet.put(state.watched, run.id)}, [job(&watch(&1, run))]}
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
  def look_again(_event, ctx, state) do
    {state, labels} = label(ctx, state)
    {:noreply, state, labels}
  end

  def readable_name(name) do
    name = String.trim(name || "")

    if name =~ ~r/^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i,
      do: "",
      else: String.slice(name, 0, 128)
  end

  # The panes of the terminals that are there have the session's name, those they have left and had it from here have none.
  defp label(ctx, state) do
    name = readable_name(ctx.session.name)

    named =
      if name == "", do: %{}, else: Map.new(here(ctx, state), fn {_id, pane} -> {pane, name} end)

    labels = state.labels |> Map.new(fn {pane, _label} -> {pane, ""} end) |> Map.merge(named)

    changed =
      for {pane, label} <- labels, state.labels[pane] != label, do: label_pane(ctx, pane, label)

    {%{state | labels: labels}, changed}
  end

  # (with a key, so that the last one stays)
  defp label_pane(ctx, pane, label),
    do: job(&set_block_label(&1, ctx.session.id, pane, label), key: "label " <> pane)

  # A terminal that goes to another session of this chi leaves one and comes to the other in the same pane, at the same time. Rex
  # does not say whose label it is, so all sessions here know who has given it last (hence not in the state): only that one clears it.
  defp set_block_label(job, session, pane, label) do
    owner = {:chi_rex_label, pane}
    data = JSON.encode!(%{block_id: pane, label: label})

    in_turn = fn ->
      if label != "", do: :persistent_term.put(owner, session)

      if :persistent_term.get(owner, session) == session,
        do: rex(job, ["api", "call", "-s", pane, "session.set_block_label", data], 5000)
    end

    :global.trans({owner, self()}, in_turn, [node()])
    if label == "", do: Job.call(job, {:cleared, pane})
    []
  end

  # (the jobs were stopped, also one that was clearing the label of a pane just left)
  @impl Chi.Extension
  def terminate(reason, ctx, state) do
    for {pane, label} <- state.labels,
        reason == :end or label == "",
        do: label_pane(ctx, pane, "")
  end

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
    in_pane(ctx, state, fn pane ->
      {:ok,
       ["window", "new", "-s", pane, "Diff", "-c", ctx.cwd, "--keep-open", "--json", "--"] ++
         ["sh", "-c", @diff, "sh" | String.split(args)]}
    end)
  end

  @doc false
  def shell(args, ctx, state), do: in_pane(ctx, state, &shell_args(&1, ctx.cwd, args))

  defp in_pane(ctx, state, argv) do
    with pane when pane != nil <- pane(ctx, state), {:ok, argv} <- argv.(pane) do
      {:reply, {:job, &run_command(&1, argv)}, state}
    else
      nil -> {:noreply, state, [notify(@no_window, level: :warning)]}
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

  # Of the terminal that has asked, else the last one that has come of those still there; `nil`: there is none.
  defp pane(ctx, state) do
    here = here(ctx, state)

    with {_id, pane} <- List.keyfind(here, ctx.client && ctx.client.id, 0, List.first(here)),
         do: pane
  end

  defp here(ctx, state) do
    there = for client <- Session.clients(ctx), do: client.id
    Enum.filter(state.said, fn {id, _pane} -> id in there end)
  end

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
    case Job.call(job, :runs) do
      {nil, _runs} -> {:error, @no_window}
      {block, runs} -> run_beside(block, runs, args, job)
    end
  end

  defp run_beside(block, runs, args, job) do
    for {_id, run} <- runs, is_integer(exit_status(job, run)), do: forget(job, run)
    columns = block_json(job, block, "size")["columns"]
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
      run = Job.call(job, {:add, pane, args["command"]})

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
    do: rex(job, ["send-key", "-s", run.pane, "-b", run.pane, "ctrl+c"])

  defp forget(job, run) do
    with {:ok, _} <- rex(job, ["block", "close", "-s", run.pane, run.pane]),
         do: Job.call(job, {:forget, run.id})
  end

  defp wait_for(job, run, seconds) do
    argv = ["wait", "-s", run.pane, run.pane, "--for", "#{seconds}s", "--json"]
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
    do: exit_code(block_json(job, run.pane, "process")["last_exit"])

  defp block_json(job, pane, method) do
    case rex(job, ["block", "call", "-s", pane, "-b", pane, method]) do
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
    case rex(job, ["capture", "-s", run.pane, "-b", run.pane, "--trim", "--unwrap"], 15_000) do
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
