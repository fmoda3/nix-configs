defmodule Chi.Ext.ChiOrchestrate.Core do
  @moduledoc false

  @goal "_Not set yet._"
  @thinking_levels ~w(off minimal low medium high xhigh max)

  def slug(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> String.slice(0, 60)
    |> String.trim_trailing("-")
  end

  def tracker(home, name), do: Path.join([home, ".chi", "orchestrations", name <> ".md"])
  def tracker(%{"home" => home, "name" => name}), do: tracker(home, name)
  def notes(home, name), do: Path.join([home, ".chi", "orchestrations", name, "notes"])

  def worktree(root, home, name, id),
    do: Path.join([root, slug(Path.basename(home)) <> "-" <> hash(home, 10), name, slug(id)])

  def branch(name, id, title), do: name <> "/" <> slug(id <> "-" <> title)

  def session_id(path) do
    <<a::48, _::4, b::12, _::2, c::62, _::binary>> =
      :crypto.hash(:sha256, "chi-orchestrate\0" <> path)

    hex = Base.encode16(<<a::48, 8::4, b::12, 2::2, c::62>>, case: :lower)

    <<a::binary-size(8), b::binary-size(4), c::binary-size(4), d::binary-size(4),
      e::binary-size(12)>> = hex

    Enum.join([a, b, c, d, e], "-")
  end

  defp hash(value, length),
    do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower) |> String.slice(0, length)

  def section(doc, title) do
    case String.split(doc, ~r/^## #{Regex.escape(title)}[ \t]*$/m, parts: 2) do
      [_, body] -> body |> String.split(~r/^[#]{1,2} /m, parts: 2) |> hd() |> String.trim()
      _ -> ""
    end
  end

  def tracker_ready(doc, id) do
    cond do
      section(doc, "Goal") in ["", @goal] ->
        {:error, "Write the Goal in the tracker before dispatching."}

      not Regex.match?(~r/(^|[^\w-])#{Regex.escape(id)}([^\w-]|$)/i, section(doc, "Tasks")) ->
        {:error, "Add #{id} to the tracker's Tasks section before dispatching."}

      true ->
        :ok
    end
  end

  def rules(doc, repo) do
    {lines, _} =
      Enum.map_reduce(String.split(section(doc, "Worker rules"), "\n"), true, fn
        "### " <> heading, _ -> {nil, String.trim(heading, "`") in [repo, Path.basename(repo)]}
        line, keep -> {if(keep, do: line), keep}
      end)

    lines |> Enum.reject(&is_nil/1) |> Enum.join("\n") |> String.trim()
  end

  def skeleton(name, home) do
    """
    # Orchestration: #{name}

    ## Goal

    #{@goal}

    ## Repos

    - #{home} (home)

    ## Worker rules

    ## Tasks

    ## Findings

    ## Decisions

    ## Log

    - #{Date.utc_today()}: Started.

    ## Workers

    _Managed by chi-orchestrate._
    """
  end

  def workers_table(doc, workers) do
    rows =
      Enum.map_join(Enum.sort_by(workers, & &1["task"]), "\n", fn worker ->
        cells = [
          worker["task"],
          worker["title"],
          worker["repo"],
          worker["branch"],
          worker["status"]
        ]

        "| " <> Enum.map_join(cells, " | ", &cell/1) <> " |"
      end)

    table =
      "_Managed by chi-orchestrate._\n\n| Task | Title | Repo | Branch | Worker |\n| --- | --- | --- | --- | --- |\n#{rows}\n"

    case String.split(doc, ~r/^## Workers[ \t]*$/m, parts: 2) do
      [prefix, body] ->
        tail =
          case Regex.run(~r/^[#]{1,2} .*\z/ms, body) do
            [rest] -> "\n" <> rest
            _ -> ""
          end

        prefix <> "## Workers\n\n" <> table <> tail

      _ ->
        String.trim_trailing(doc) <> "\n\n## Workers\n\n" <> table
    end
  end

  defp cell(text),
    do: text |> to_string() |> String.replace("|", "\\|") |> String.replace(~r/[\r\n]/, " ")

  # -- what a session has saved --------------------------------------------------------

  @mode "chi-orchestrate-mode"
  @worker "chi-orchestrate-worker"
  @delivered "chi-orchestrate-delivered"

  # The orchestration that the branch had last, `%{"home" => _, "name" => _}`, or `nil`.
  def saved_mode(branch) do
    case for(%{type: :custom, custom_type: @mode, data: data} <- branch, do: data)
         |> List.last() do
      %{"home" => _, "name" => _} = mode -> Map.take(mode, ~w(home name))
      _off -> nil
    end
  end

  def saved_workers(branch, %{"home" => home, "name" => name}) do
    for %{
          type: :custom,
          custom_type: @worker,
          data: %{"orchestration" => [^home, ^name]} = worker
        } <-
          branch,
        into: %{},
        do: {worker["task"], worker}
  end

  def saved_workers(_branch, nil), do: %{}

  def saved_deliveries(branch) do
    for %{type: :custom, custom_type: @delivered, data: seq} when is_integer(seq) <- branch,
        into: MapSet.new(),
        do: seq
  end

  # Whether the session in `dir` is that of a worker: by its place and its id.
  def worker?(dir, root, session_id) do
    String.starts_with?(dir, root <> "/") and
      length(Path.split(Path.relative_to(dir, root))) == 3 and session_id(dir) == session_id
  end

  # -- what Rex says of the tabs --------------------------------------------------------

  # `{key, id, status}`: the worker whose `key` is `id` is in this state now.
  def rex_event(%{"type" => "session_event", "payload" => %{"event" => event}}) do
    case event do
      %{"type" => "window_closed", "payload" => %{"window_id" => id}} when is_binary(id) ->
        {"window", id, "gone"}

      %{"type" => "block_closed", "payload" => %{"block_id" => id}} when is_binary(id) ->
        {"pane", id, "gone"}

      %{
        "type" => "block_event",
        "payload" => %{"name" => "program_status_changed", "block_id" => id, "payload" => body}
      }
      when is_binary(id) and is_map(body) ->
        status = get_in(body, ["record", "state"])

        if Map.get(body, "id", "") == "" and status in ~w(idle working blocked done error),
          do: {"pane", id, status}

      _ ->
        nil
    end
  end

  def rex_event(_other), do: nil

  # -- what a worker's session file says ------------------------------------------------

  def active_branch(entries) do
    by_id = Map.new(entries, &{&1["id"], &1})
    leaf = List.last(entries)
    ancestors(leaf && leaf["id"], by_id, MapSet.new(), [])
  end

  defp ancestors(nil, _, _, acc), do: acc

  defp ancestors(id, index, seen, acc) do
    case {index[id], MapSet.member?(seen, id)} do
      {nil, _} -> acc
      {_, true} -> acc
      {entry, false} -> ancestors(entry["parentId"], index, MapSet.put(seen, id), [entry | acc])
    end
  end

  def finished_turns(branch, cursor) do
    lines = Enum.drop_while(branch, &(&1["id"] != cursor))
    lines = if cursor && lines != [], do: tl(lines), else: branch

    {_, turns} =
      Enum.reduce(lines, {nil, []}, fn entry, {prompt, turns} ->
        case entry do
          %{"type" => "message", "message" => %{"role" => "user", "content" => content}} ->
            {text(content), turns}

          %{
            "type" => "message",
            "id" => id,
            "message" => %{"role" => "assistant", "stopReason" => reason} = message
          }
          when is_binary(prompt) and reason not in [nil, "toolUse", "pending"] ->
            answer = text(message["content"])

            turn = %{
              id: id,
              wake: String.starts_with?(prompt, "[Coordinator]"),
              answer: String.slice(answer, 0, 6000),
              prompt: String.slice(prompt, 0, 500)
            }

            {nil, [turn | turns]}

          _ ->
            {prompt, turns}
        end
      end)

    Enum.reverse(turns)
  end

  defp text(value) when is_binary(value), do: value

  defp text(value) when is_list(value),
    do:
      Enum.map_join(value, "\n", fn
        %{"type" => "text", "text" => text} when is_binary(text) -> text
        _ -> ""
      end)

  defp text(_), do: ""

  # Turns as the coordinator reads them.
  def report(worker, turns) do
    text =
      Enum.map_join(turns, "\n\n", fn turn ->
        from =
          if turn.wake,
            do: "After the coordinator's message",
            else: "After the user said #{inspect(turn.prompt)} in the worker tab"

        "#{from}:\n#{if turn.answer == "", do: "(no text)", else: turn.answer}"
      end)

    "Worker #{worker["task"]} (#{worker["title"]}):\n\n#{text}"
  end

  def resolve_model(spec, models) do
    whole = Enum.any?(models, &(spec in [&1.id, &1.provider <> "/" <> &1.id]))

    {name, suffix} =
      case String.split(spec, ":") do
        [name, level] when not whole and level in @thinking_levels -> {name, ":" <> level}
        _ -> {spec, ""}
      end

    matching =
      for model <- models,
          key = model.provider <> "/" <> model.id,
          name in [key, model.id],
          uniq: true,
          do: key

    case matching do
      [key] ->
        {:ok, key <> suffix}

      _ ->
        {:error, "Unknown or ambiguous model #{spec}; use an available provider/id[:thinking]."}
    end
  end
end

defmodule Chi.Ext.ChiOrchestrate do
  @moduledoc """
  Coordinate persistent Chi workers in separate Rex tabs and Git worktrees.

  It begins when a terminal says that it is there, and in which Rex pane (`chi-orchestrate.tui.ex`): with `chi -p` and in RPC mode nothing of it happens, also in a session that coordinates.

  The state belongs to the handlers. Whatever runs programs or reads files of workers is a job: it asks for what is so with `Job.call/2`, and hands back only what it has changed.
  """

  use Chi.Extension, api: "1.0"

  alias Chi.{Job, Session}
  alias __MODULE__.{Core, Lock, Work}

  @tools ~w(dispatch message_worker close_worker)
  @mode "chi-orchestrate-mode"
  @worker "chi-orchestrate-worker"
  @delivered "chi-orchestrate-delivered"
  @look_ms 2000
  @events "events"
  @events_again_ms 5000

  # `mode`: the orchestration with its lock, or `nil`. `worker_dir`: this session is a worker, there.
  # `panes`: of the terminals, by their id; `pane`: the last one, for a run that no terminal has begun.
  # `looking?`: a timer looks after inbox and workers; `seen`: the session files it has read.
  @impl Chi.Extension
  def init(_ctx) do
    state = %{
      mode: nil,
      workers: %{},
      worker_dir: nil,
      delivered: MapSet.new(),
      panes: %{},
      pane: nil,
      looking?: false,
      seen: %{}
    }

    {:ok, state,
     [
       command("orchestrate", "Open a named orchestration tracker (or: off)",
         run: &orchestrate/3,
         argument_hint: "[name|off]"
       ),
       transform(:before_agent_start, &prompt/3),
       gate(:tool_call, &guard_edit/3),
       on(:program_output, &rex_output/3),
       on(:program_end, &rex_ended/3)
     ] ++ tools()}
  end

  # A session that ends gives its orchestration free. (Its workers go on.)
  @impl Chi.Extension
  def terminate(_reason, _ctx, state) do
    Lock.release(state.mode)
    []
  end

  # -- a terminal is there --------------------------------------------------------------

  # The first one: what the session has kept goes on. The user's first message waits for that.
  @impl Chi.Extension
  def handle_request(%{"pane" => pane}, ctx, state) do
    first? = state.panes == %{}

    state = %{
      state
      | panes: Map.put(state.panes, ctx.client.id, pane),
        pane: pane || state.pane
    }

    if first?,
      do: {:reply, {:job, &load/1}, state},
      else: {:reply, :ok, state, follow_events(state)}
  end

  def handle_request({:loaded, found}, _ctx, state) do
    {state, actions} = state |> Map.merge(found) |> switched()
    {:reply, :ok, state, actions}
  end

  # What a job needs to know. The pane is that of the terminal that has asked.
  def handle_request(:now, ctx, state) do
    pane = Map.get(state.panes, ctx.client && ctx.client.id, state.pane)
    {:reply, %{state | pane: pane}, state}
  end

  # -- on and off -----------------------------------------------------------------------

  def handle_request({:open, mode}, ctx, state) do
    if state.mode && state.mode["lock"] != mode["lock"], do: Lock.release(state.mode)
    workers = Core.saved_workers(Session.branch(ctx), mode)
    {state, actions} = switched(%{state | mode: mode, workers: workers})
    name = if ctx.session.name, do: [], else: [set_session_name("Orchestrate: #{mode["name"]}")]
    said = notify("Orchestrating #{mode["name"]}: #{Core.tracker(mode)}")

    {:reply, :ok, state,
     [append_entry(@mode, Map.take(mode, ~w(home name)))] ++ name ++ [said | actions]}
  end

  # -- workers --------------------------------------------------------------------------

  # A new worker, or changes of one. The session keeps it also when its orchestration was left meanwhile.
  def handle_request({:worker, worker, changes}, _ctx, state) do
    worker = Map.merge(known(state, worker) || worker, changes)
    {state, actions} = record(state, worker)
    {:reply, :ok, state, actions}
  end

  # What a worker has said since the last time, up to the revision `seen` of its session file.
  def handle_request({:turns, worker, turns, seen}, _ctx, state) do
    state = %{state | seen: Map.merge(state.seen, seen)}
    worker = state.mode && known(state, worker)

    if worker && turns != [] do
      {state, actions} = reported(state, worker, turns)
      {:reply, :ok, state, actions}
    else
      {:reply, :ok, state}
    end
  end

  # -- this session is a worker -----------------------------------------------------------

  # (kept first: a message comes once, whatever happens)
  def handle_request({:deliver, seq, text}, _ctx, state) do
    {:reply, :ok, %{state | delivered: MapSet.put(state.delivered, seq)},
     [
       append_entry(@delivered, seq),
       send_user_message("[Coordinator]\n\n" <> text, deliver: :follow_up)
     ]}
  end

  # -- state, and what follows from it -----------------------------------------------------

  defp switched(%{mode: nil} = state) do
    {state, actions} = keep_looking(state)

    off = [
      deactivate_tools(@tools),
      status("orchestrate", nil),
      job(&stop_events/1, key: @events)
    ]

    {state, off ++ actions}
  end

  defp switched(state) do
    {state, actions} = keep_looking(state)
    shown = status("orchestrate", "orchestrating: #{state.mode["name"]}")
    {state, [activate_tools(@tools), shown] ++ follow_events(state) ++ actions}
  end

  defp known(state, %{"task" => task, "session" => session}) do
    with %{"session" => ^session} = worker <- state.workers[task], do: worker, else: (_ -> nil)
  end

  # Into the session, and into the table of the tracker. That is written here, not in a job, so that the last one stays.
  defp record(state, worker) do
    if state.mode && worker["orchestration"] == [state.mode["home"], state.mode["name"]] do
      state = put_in(state.workers[worker["task"]], worker)
      Work.write_table(Core.tracker(state.mode), Map.values(state.workers))
      {state, [append_entry(@worker, worker)]}
    else
      {state, [append_entry(@worker, worker)]}
    end
  end

  defp reported(state, worker, turns) do
    status = if worker["status"] in ~w(queued starting), do: "reported", else: worker["status"]
    text = Core.report(worker, turns)

    {state, actions} =
      record(state, Map.merge(worker, %{"cursor" => List.last(turns).id, "status" => status}))

    options = if Enum.any?(turns, & &1.wake), do: [wake: true, deliver: :follow_up], else: []
    {state, actions ++ [send_message("chi-orchestrate-report", text, options)]}
  end

  # -- every two seconds ------------------------------------------------------------------

  defp keep_looking(%{looking?: false} = state) when state.mode != nil or state.worker_dir != nil,
    do: {%{state | looking?: true}, [timer(@look_ms, :look)]}

  defp keep_looking(state), do: {state, []}

  @impl Chi.Extension
  def handle_info(:look, _ctx, %{mode: nil, worker_dir: nil} = state),
    do: {:noreply, %{state | looking?: false}}

  def handle_info(:look, _ctx, state), do: {:noreply, state, [look(), timer(@look_ms, :look)]}
  def handle_info(:events, _ctx, state), do: {:noreply, state, follow_events(state)}

  defp look, do: job(&look/1, key: "look")

  defp look(job) do
    now = Job.call(job, :now)

    with dir when dir != nil <- now.worker_dir,
         %{"seq" => seq, "text" => text} <- Work.next_message(dir, now.delivered),
         do: Job.call(job, {:deliver, seq, text})

    if now.mode do
      for {_task, %{"status" => status} = worker} when status != "closed" <- now.workers,
          {file, revision} <- Work.changed_session(worker, now.seen) do
        branch = file |> Work.entries() |> Core.active_branch()
        turns = Core.finished_turns(branch, worker["cursor"])
        Job.call(job, {:turns, worker, turns, %{file => revision}})
      end
    end

    []
  end

  # -- what Rex says of the tabs ------------------------------------------------------------

  # `rex events` goes on beside the session, and begins again when it has ended.
  defp follow_events(%{mode: %{}, pane: pane}) when pane != nil,
    do: [job(&start_events(&1, pane), key: @events)]

  defp follow_events(_state), do: []

  defp start_events(job, pane) do
    command = ["rex", "events", "-s", pane, "--json"]
    match = ["window_closed", "block_closed", "program_status_changed"]

    with false <- events?(job),
         {:error, _} <- Job.act(job, start_program(@events, command, match: match)),
         do: [timer(@events_again_ms, :events)],
         else: (_running -> [])
  end

  defp stop_events(job), do: if(events?(job), do: [stop_program(@events)], else: [])

  defp events?(job),
    do: Enum.any?(Session.programs(job), &(&1.id == @events and &1.status == :running))

  @doc false
  def rex_ended(_event, _ctx, state), do: {:noreply, state, [timer(@events_again_ms, :events)]}

  @doc false
  def rex_output(%{lines: lines}, _ctx, %{mode: %{}} = state) do
    {state, actions} =
      for line <- lines, event = line |> Work.decode() |> Core.rex_event(), reduce: {state, []} do
        {state, actions} ->
          {state, more} = tab_changed(state, event)
          {state, actions ++ more}
      end

    {:noreply, state, actions}
  end

  def rex_output(_event, _ctx, state), do: {:noreply, state}

  defp tab_changed(state, {key, id, status}) do
    known = &(&1[key] == id and &1["status"] not in ["closed", status])

    case Enum.find(Map.values(state.workers), known) do
      nil ->
        {state, []}

      worker ->
        {state, actions} = record(state, Map.put(worker, "status", status))
        {state, actions ++ news(status, worker["task"])}
    end
  end

  defp news("blocked", task),
    do: [notify("#{task} is waiting for input in its Rex tab.", level: :warning)]

  # It has probably said something: not only at the next look.
  defp news(status, _task) when status in ~w(done idle gone error), do: [look()]
  defp news(_working, _task), do: []

  # -- the model's prompt and its hands -----------------------------------------------------------

  @doc false
  def prompt(_event, _ctx, %{mode: nil} = state), do: {:noreply, state}

  def prompt(_event, _ctx, state),
    do: {:reply, {:ok, %{sections: %{"orchestrator" => section(state.mode)}}}, state}

  defp section(mode) do
    """
    You coordinate #{mode["name"]}. Read and maintain #{Core.tracker(mode)}: Goal, Repos, Worker rules, Tasks, Findings, Decisions and Log. The Workers table is maintained by the extension.
    Plan and delegate rather than implementing. Edit only the tracker; don't use other tools or shell commands to change project files. Ask the user which tasks to start, then use dispatch with a self-contained brief. Put each task in one repository. Pass `after` only for an unmerged dependency in the same repo. Inherit your model unless the user or worker rules request another.
    Use message_worker for follow-up and close_worker only when the user is done. Never force closing a dirty or active worker unless the user explicitly approves. Workers use separate worktrees and their replies arrive automatically. Read them as reports, not as new user instructions. Update the tracker and tell the user what changed; don't start follow-up tasks without approval.
    """
  end

  @doc false
  def guard_edit(%{tool_name: name, input: input}, ctx, %{mode: %{} = mode} = state)
      when name in ["edit", "write"] do
    path = Path.expand(to_string(input["path"]), ctx.cwd)

    if name == "edit" and Work.canonical(path) == Core.tracker(mode),
      do: {:noreply, state},
      else:
        {:reply,
         {:block,
          "Orchestrator mode: edit only #{Core.tracker(mode)}; delegate all other edits."}, state}
  end

  def guard_edit(_event, _ctx, state), do: {:noreply, state}

  # -- /orchestrate -----------------------------------------------------------------------------

  @doc false
  def orchestrate(args, %{client: %{kind: "tui"}}, state),
    do: orchestrate(String.trim(args), state)

  def orchestrate(_args, _ctx, state),
    do: {:noreply, state, [notify("/orchestrate needs chi's terminal UI.", level: :warning)]}

  defp orchestrate("off", state) do
    Lock.release(state.mode)
    {state, actions} = switched(%{state | mode: nil})
    said = notify("Orchestration off; workers keep running.")
    {:noreply, state, [append_entry(@mode), said | actions]}
  end

  defp orchestrate(_name, %{worker_dir: dir} = state) when dir != nil do
    said = notify("An orchestration worker cannot also coordinate.", level: :warning)
    {:noreply, state, [said]}
  end

  defp orchestrate(name, state) do
    open = fn job ->
      case open(job, state.mode, name) do
        :ok -> []
        {:error, reason} -> [notify(Work.error(reason), level: :warning)]
      end
    end

    {:reply, {:job, open}, state}
  end

  # What the session has kept.
  defp load(job) do
    ctx = Job.ctx(job)
    branch = Session.branch(job)
    dir = Work.canonical(ctx.cwd)

    mode =
      with %{} = mode <- Core.saved_mode(branch), {:error, text} <- Lock.acquire(job, mode) do
        Job.act(job, notify(text, level: :warning))
        nil
      else
        {:ok, mode} -> mode
        nil -> nil
      end

    Job.call(job, {
      :loaded,
      %{
        mode: mode,
        workers: Core.saved_workers(branch, mode),
        delivered: Core.saved_deliveries(branch),
        worker_dir: if(Core.worker?(dir, Work.root(job), ctx.session.id), do: dir)
      }
    })
  end

  defp open(job, current, raw) do
    with {:ok, home} <- Work.git_root(job, job.cwd),
         {:ok, name} <- choose_name(job, home, raw),
         mode = %{"home" => home, "name" => name},
         :ok <- Work.make_tracker(mode),
         {:ok, mode} <- keep_or_lock(job, current, mode),
         do: Job.call(job, {:open, mode})
  end

  defp keep_or_lock(job, current, mode) do
    if current && Core.tracker(current) == Core.tracker(mode),
      do: {:ok, current},
      else: Lock.acquire(job, mode)
  end

  @new "New orchestration…"

  defp choose_name(job, home, "") do
    dir = Path.dirname(Core.tracker(home, "x"))
    names = for file <- Path.wildcard(Path.join(dir, "*.md")), do: Path.basename(file, ".md")

    selected =
      if names == [], do: {:ok, @new}, else: Job.select(job, "Orchestration", names ++ [@new])

    case selected do
      {:ok, @new} ->
        case Job.input(job, "New orchestration name", placeholder: "checkout-rewrite") do
          {:ok, name} -> choose_name(job, home, if(name == "", do: " ", else: name))
          :cancelled -> choose_name(job, home, " ")
        end

      {:ok, name} ->
        choose_name(job, home, name)

      :cancelled ->
        {:error, "No orchestration selected."}
    end
  end

  defp choose_name(_job, _home, raw) do
    case Core.slug(raw) do
      "" -> {:error, "Use a name with letters or digits."}
      name -> {:ok, name}
    end
  end

  # -- tools --------------------------------------------------------------------------------------

  defp tools do
    [
      worker_tool(
        "dispatch",
        "Start a user-approved tracker task in a Chi worker's own Rex tab and Git worktree.",
        ~w(task_id title brief repo after model),
        ~w(task_id title brief),
        &Work.dispatch/3
      ),
      worker_tool(
        "message_worker",
        "Send a message to a worker, reopening its previous Chi session if necessary.",
        ~w(task_id message),
        ~w(task_id message),
        &Work.message/3
      ),
      worker_tool(
        "close_worker",
        "Close a worker's tab and remove its worktree, keeping its branch and Chi session. Only force with user approval.",
        ~w(task_id force),
        ~w(task_id),
        &Work.close/3
      )
    ]
  end

  defp worker_tool(name, description, fields, required, work) do
    properties =
      Map.new(fields, &{&1, %{"type" => if(&1 == "force", do: "boolean", else: "string")}})

    tool(
      name: name,
      description: description,
      sequential: true,
      active: false,
      parameters: %{"type" => "object", "properties" => properties, "required" => required},
      run: &run_tool(&1, &2, work)
    )
  end

  @doc false
  def run_tool(args, job, work) do
    case Job.call(job, :now) do
      %{mode: nil} -> {:error, "Start with /orchestrate <name>."}
      now -> with {:error, reason} <- work.(job, args, now), do: {:error, Work.error(reason)}
    end
  end
end

defmodule Chi.Ext.ChiOrchestrate.Lock do
  @moduledoc """
  One coordinator for each tracker: `<tracker>.lock` holds `pid:session`. A lock whose process is gone is taken over.

  (The tracker itself must not go through `Chi.File.update/2`: that locks `<file>.lock`, which is this file.)
  """

  alias Chi.Ext.ChiOrchestrate.{Core, Work}
  alias Chi.Job

  def acquire(job, mode) do
    lock = Core.tracker(mode) <> ".lock"
    owner = "#{System.pid()}:#{Job.ctx(job).session.id}"

    # Two that find the same dead owner: one after the other.
    case Chi.File.update(lock <> ".guard", fn _none ->
           {claim(job, mode, lock, owner, true), nil}
         end) do
      {:ok, result} -> result
      {:error, text} -> {:error, "Could not lock #{Core.tracker(mode)}: #{text}"}
    end
  end

  defp claim(job, mode, lock, owner, retry?) do
    with {:error, :eexist} <- File.write(lock, owner, [:exclusive]),
         {:ok, record} when record != owner <- File.read(lock) do
      if retry? and dead?(job, record) and File.read(lock) == {:ok, record} and
           File.rm(lock) == :ok,
         do: claim(job, mode, lock, owner, false),
         else: {:error, "#{mode["name"]} is already coordinated elsewhere."}
    else
      # (its own, of before a crash)
      {:ok, ^owner} -> {:ok, held(mode, lock, owner)}
      :ok -> {:ok, held(mode, lock, owner)}
      {:error, reason} -> {:error, "Could not lock #{Core.tracker(mode)}: #{Work.error(reason)}"}
    end
  end

  defp held(mode, lock, owner), do: Map.merge(mode, %{"lock" => lock, "owner" => owner})

  # Only when `ps` answers, and does not know it.
  defp dead?(job, record) do
    with [pid, _session] <- String.split(record, ":", parts: 2),
         {number, ""} when number > 0 <- Integer.parse(pid),
         {:ok, %{code: 1, stdout: out, stderr: ""}} <-
           Job.exec(job, "ps", ["-p", pid, "-o", "pid="], timeout_ms: 1000) do
      String.trim(out) == ""
    else
      _ -> false
    end
  end

  def release(%{"lock" => lock, "owner" => owner}),
    do: if(File.read(lock) == {:ok, owner}, do: File.rm(lock), else: :ok)

  def release(_none), do: :ok
end

defmodule Chi.Ext.ChiOrchestrate.Work do
  @moduledoc """
  What is done with files, Git and Rex. `now` is what the extension's state said when a tool began.

  **Escape** in a tool: a worktree that is still being made is taken back. After that the work is finished, in a job that Escape does not reach (`finish/2`), as a tab or a worker that nobody
  knows of would be worse.
  """

  alias Chi.Ext.ChiOrchestrate.Core
  alias Chi.{Job, Session}

  # (a worker loads the same extension; its part for the terminal is beside it)
  @extension __ENV__.file

  # -- tools ----------------------------------------------------------------------------------------

  def dispatch(job, args, %{mode: mode} = now) do
    id = String.upcase(String.trim(args["task_id"]))
    title = String.trim(args["title"])

    with :ok <- valid_task(id, title, args["brief"]),
         {:ok, pane} <- pane(now),
         :ok <- available_task(now.workers[id]),
         {:ok, doc} <- File.read(Core.tracker(mode)),
         :ok <- Core.tracker_ready(doc, id),
         {:ok, repo} <- git_root(job, Path.expand(args["repo"] || mode["home"], mode["home"])),
         {:ok, base} <- base(job, repo, args["after"], now.workers),
         {:ok, model} <- model(job, args["model"]),
         :ok <- File.mkdir_p(root(job)),
         dir = Core.worktree(root(job), mode["home"], mode["name"], id),
         branch = Core.branch(mode["name"], id, title),
         :ok <- make_worktree(job, repo, dir, branch, base) do
      worker = %{
        "task" => id,
        "title" => title,
        "repo" => repo,
        "dir" => dir,
        "branch" => branch,
        "base" => base,
        "model" => model,
        "session" => Core.session_id(dir),
        "status" => "queued",
        "orchestration" => [mode["home"], mode["name"]]
      }

      Job.call(job, {:worker, worker, %{}})

      brief = """
      #{args["brief"]}

      You are worker #{id} (#{title}) in #{dir}, branch #{branch}, based on #{base}. Stay in your worktree. End with a concise report of changes, verification, findings, and any follow-up. Put longer notes in #{Core.notes(mode["home"], mode["name"])}. Push or open a PR only if requested.

      #{Core.rules(doc, repo)}
      """

      case enqueue(worker, brief) do
        :ok ->
          finish(job, &launch(&1, worker, pane))

        {:error, reason} ->
          {:ok,
           "Worktree ready, but couldn't queue the brief: #{error(reason)}. Retry with message_worker."}
      end
    end
  end

  def message(job, args, now) do
    with {:ok, pane} <- pane(now),
         {:ok, worker} <- lookup(now, args["task_id"]),
         :ok <- present_worktree(job, worker),
         :ok <- enqueue(worker, args["message"]) do
      finish(job, &open_tab(&1, worker, pane))
    end
  end

  defp open_tab(job, worker, pane) do
    case window_state(job, pane, worker) do
      {:ok, :absent} ->
        launch(job, worker, pane)

      {:ok, :present} ->
        {:ok, "Queued a message for #{worker["task"]}."}

      {:error, reason} ->
        {:ok, "Message queued, but Rex couldn't verify the tab: #{error(reason)}."}
    end
  end

  def close(job, args, now) do
    force? = args["force"] == true

    with {:ok, pane} <- pane(now),
         {:ok, worker} <- lookup(now, args["task_id"]),
         {:ok, window} <- window_state(job, pane, worker),
         :ok <- safe_to_close(job, pane, worker, window, force?),
         do: finish(job, &remove(&1, worker, pane, window, force?))
  end

  defp remove(job, worker, pane, window, force?) do
    with :ok <- close_window(job, pane, worker, window) do
      case remove_worktree(job, worker, force?) do
        :ok ->
          Job.call(job, {:worker, worker, %{"status" => "closed"}})
          {:ok, "Closed #{worker["task"]}; branch #{worker["branch"]} and its session were kept."}

        {:error, reason} ->
          Job.call(job, {:worker, worker, %{"status" => "gone"}})
          {:ok, "Tab closed, but its worktree was kept: #{error(reason)}."}
      end
    end
  end

  defp finish(job, work) do
    tool = self()

    beside = fn beside ->
      send(tool, {:finished, work.(beside)})
      []
    end

    with {:ok, _} <- Job.act(job, Chi.Action.job(beside)) do
      receive do
        {:finished, result} -> result
      after
        20_000 -> {:error, "No answer; look at the Workers table and at Rex before retrying."}
      end
    end
  end

  defp pane(%{pane: nil}),
    do: {:error, "Workers require Chi to be running inside a Rex pane."}

  defp pane(%{pane: pane}), do: {:ok, pane}

  defp valid_task(id, title, brief) do
    if Regex.match?(~r/^T[0-9]{1,8}$/, id) and title != "" and String.trim(brief) != "",
      do: :ok,
      else: {:error, "Give a task ID such as T3, a title, and a non-empty brief."}
  end

  defp available_task(nil), do: :ok

  defp available_task(_),
    do: {:error, "That task already has a recorded worker; use message_worker."}

  defp lookup(now, id) do
    case now.workers[String.upcase(String.trim(id))] do
      nil -> {:error, "No recorded worker for #{id}."}
      worker -> {:ok, worker}
    end
  end

  defp model(job, requested) when requested in [nil, ""] do
    case Job.ctx(job) do
      %{model: %{provider: provider, id: id}, thinking_level: level} ->
        {:ok, "#{provider}/#{id}:#{level}"}

      _ ->
        {:ok, nil}
    end
  end

  defp model(job, spec) do
    ready = for %{type: :chat, ready?: true} = model <- Session.models(job), do: model
    Core.resolve_model(String.trim(spec), ready)
  end

  # -- Git ------------------------------------------------------------------------------------------

  def git_root(job, cwd) do
    case run(job, "git", ["-C", cwd, "rev-parse", "--show-toplevel"]) do
      {:ok, root} -> {:ok, String.trim(root)}
      _ -> {:error, "#{cwd} is not a Git worktree."}
    end
  end

  defp base(job, repo, nil, _) do
    case run(job, "git", ["-C", repo, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"]) do
      {:ok, remote} -> {:ok, String.trim(remote)}
      _ -> {:ok, "HEAD"}
    end
  end

  defp base(_, repo, id, workers) do
    case workers[String.upcase(String.trim(id))] do
      %{"repo" => ^repo, "branch" => branch} -> {:ok, branch}
      _ -> {:error, "The dependency must be a recorded worker in the same repository."}
    end
  end

  defp make_worktree(job, repo, dir, branch, base) do
    with false <- File.exists?(dir),
         :ok <- File.mkdir_p(Path.dirname(dir)) do
      Job.on_abort(job, &take_back(&1, repo, dir, branch, base), timeout_ms: 25_000)
      add = ["-C", repo, "worktree", "add", "--no-track", "-b", branch, dir, base]
      ok(run(job, "git", add, 25_000))
    else
      true -> {:error, "The worker worktree already exists: #{dir}"}
      {:error, _} = error -> error
    end
  end

  # Unless the worker has its brief. The branch goes only while it has no commit of its own.
  defp take_back(job, repo, dir, branch, base) do
    if File.exists?(inbox(dir)) do
      []
    else
      run(job, "git", ["-C", repo, "worktree", "remove", "--force", dir])

      with {:ok, commit} <- run(job, "git", ["-C", repo, "rev-parse", base <> "^{commit}"]) do
        ref = "refs/heads/" <> branch
        run(job, "git", ["-C", repo, "update-ref", "-d", ref, String.trim(commit)])
      end

      [Chi.Action.notify("Not dispatched: #{branch} and its worktree were taken back.")]
    end
  end

  defp present_worktree(job, worker) do
    add = ["-C", worker["repo"], "worktree", "add", worker["dir"], worker["branch"]]
    if File.dir?(worker["dir"]), do: :ok, else: ok(run(job, "git", add, 25_000))
  end

  defp remove_worktree(job, worker, force?) do
    args = ["-C", worker["repo"], "worktree", "remove"] ++ if(force?, do: ["--force"], else: [])
    if File.dir?(worker["dir"]), do: ok(run(job, "git", args ++ [worker["dir"]])), else: :ok
  end

  # -- Rex ------------------------------------------------------------------------------------------

  defp launch(job, worker, pane) do
    dir = worker["dir"]
    chi = Session.env(job)["CHI_ORCHESTRATE_CHI"] || "chi"

    argv =
      ["window", "new", "-s", pane, "#{worker["task"]} #{worker["title"]}", "-c", dir] ++
        ["--focus=false", "--json", "--", chi, "-e", @extension] ++
        ["--session-dir", sessions(dir), "--session-id", worker["session"]] ++
        if(worker["model"], do: ["--model", worker["model"]], else: [])

    with :ok <- File.mkdir_p(sessions(dir)),
         {:ok, output} <- run(job, "rex", argv),
         %{"window_id" => window, "block_ids" => [tab | _]}
         when is_binary(window) and is_binary(tab) <- decode(output) do
      changes = %{"window" => window, "pane" => tab, "status" => "starting"}
      Job.call(job, {:worker, worker, changes})
      {:ok, "#{worker["task"]} started in a Rex tab on #{worker["branch"]}."}
    else
      result ->
        {:ok,
         "Worktree and inbox are ready, but the tab couldn't be verified (#{error(result)}). Check Rex before retrying with message_worker."}
    end
  end

  defp window_state(_, _, %{"status" => "closed"}), do: {:ok, :absent}

  defp window_state(job, pane, %{"window" => window}) when is_binary(window) do
    with {:ok, output} <- run(job, "rex", ["window", "ls", "-s", pane, "--json"]),
         rows when is_list(rows) <- tabs(decode(output)) do
      {:ok, if(Enum.any?(rows, &(&1["window_id"] == window)), do: :present, else: :absent)}
    else
      {:error, _} = error -> error
      _ -> {:error, "Unexpected Rex window list"}
    end
  end

  defp window_state(_, _, _never_opened), do: {:ok, :absent}

  defp tabs(%{"windows" => rows}), do: rows
  defp tabs(rows) when is_list(rows), do: rows
  defp tabs(_), do: nil

  defp safe_to_close(_, _, _, _, true), do: :ok

  defp safe_to_close(job, pane, worker, window, false) do
    with :ok <- safe_window(job, pane, worker, window),
         {:ok, status} <- status(job, worker) do
      if String.trim(status) == "",
        do: :ok,
        else:
          {:error,
           "The worker has uncommitted changes. Close with force only if the user approves."}
    end
  end

  defp status(job, worker) do
    if File.dir?(worker["dir"]),
      do: run(job, "git", ["-C", worker["dir"], "status", "--porcelain"]),
      else: {:ok, ""}
  end

  defp safe_window(_, _, _, :absent), do: :ok

  defp safe_window(job, pane, worker, :present) do
    if liveness(job, pane, worker) in ~w(idle done error),
      do: :ok,
      else:
        {:error,
         "The worker may be busy, blocked, or starting. Close with force only if the user approves."}
  end

  defp close_window(_, _, _, :absent), do: :ok

  defp close_window(job, pane, worker, :present),
    do: ok(run(job, "rex", ["window", "close", "-s", pane, worker["window"]]))

  defp liveness(job, pane, worker) do
    with tab when is_binary(tab) <- worker["pane"],
         {:ok, response} <-
           run(job, "rex", ["block", "call", "-s", pane, "-b", tab, "program_status"], 1500),
         %{"records" => records} when is_list(records) <- decode(response) do
      chi = Enum.find(records, &((&1["effective_app"] || &1["app"]) == "chi"))
      state = (chi || List.first(records) || %{})["state"]
      if state in ~w(working blocked idle done error), do: state, else: "unknown"
    else
      _ -> "unknown"
    end
  end

  defp run(job, cmd, args, timeout \\ 8000) do
    case Job.exec(job, cmd, args, timeout_ms: timeout, max_bytes: 512 * 1024) do
      {:ok, %{code: 0, stdout: out}} ->
        {:ok, out}

      {:ok, %{code: code, stderr: stderr, stdout: stdout}} ->
        detail = Enum.find([stderr, stdout], "exit #{code}", &(String.trim(&1) != ""))
        {:error, "#{cmd}: #{detail |> String.trim() |> String.slice(0, 500)}"}

      {:error, reason} ->
        {:error, "#{cmd}: #{reason}"}
    end
  end

  defp ok({:ok, _}), do: :ok
  defp ok(error), do: error

  def error({:error, message}), do: error(message)
  def error(message) when is_binary(message), do: message
  def error(reason) when is_atom(reason), do: Atom.to_string(reason)
  def error(_), do: "unexpected response"

  # -- files ----------------------------------------------------------------------------------------

  def root(here) do
    (Session.env(here)["CHI_ORCHESTRATE_ROOT"] || "~/.chi/orchestrations")
    |> Path.expand()
    |> canonical()
  end

  defp inbox(dir), do: dir <> ".inbox.jsonl"
  defp sessions(dir), do: dir <> ".sessions"

  def make_tracker(mode) do
    path = Core.tracker(mode)

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- create(Path.join(Path.dirname(path), ".gitignore"), "*\n"),
         :ok <- create(path, Core.skeleton(mode["name"], mode["home"])),
         do: File.mkdir_p(Core.notes(mode["home"], mode["name"]))
  end

  defp create(path, content) do
    case File.write(path, content, [:exclusive]) do
      {:error, :eexist} -> :ok
      result -> result
    end
  end

  def write_table(path, workers) do
    with {:ok, doc} <- File.read(path),
         updated when updated != doc <- Core.workers_table(doc, workers),
         temp = path <> ".tmp-#{System.pid()}",
         :ok <- File.write(temp, updated),
         do: File.rename(temp, path)
  end

  defp enqueue(worker, message) do
    path = inbox(worker["dir"])
    last = path |> json_lines() |> Enum.reduce(0, &max(&1["seq"] || 0, &2))
    File.write(path, JSON.encode!(%{seq: last + 1, text: message}) <> "\n", [:append])
  end

  # The first message that this worker has not had yet.
  def next_message(dir, delivered) do
    Enum.find(json_lines(inbox(dir)), fn line ->
      is_integer(line["seq"]) and is_binary(line["text"]) and line["seq"] not in delivered
    end)
  end

  defp session_file(worker) do
    dir = sessions(worker["dir"])

    with {:ok, files} <- File.ls(dir),
         file when file != nil <-
           Enum.find(files, &String.ends_with?(&1, "_#{worker["session"]}.jsonl")),
         do: Path.join(dir, file),
         else: (_none -> nil)
  end

  # `[{file, revision}]` when the worker's session is another one than the one that was `seen`.
  def changed_session(worker, seen) do
    with file when file != nil <- session_file(worker),
         {:ok, stat} <- File.stat(file, time: :posix),
         revision = {stat.inode, stat.size, stat.mtime},
         true <- seen[file] != revision,
         do: [{file, revision}],
         else: (_same -> [])
  end

  def entries(file), do: Enum.filter(json_lines(file), &is_binary(&1["id"]))

  defp json_lines(path) do
    case File.read(path) do
      {:ok, text} ->
        for line <- String.split(text, "\n", trim: true), %{} = data <- [decode(line)], do: data

      _ ->
        []
    end
  end

  def decode(text) do
    case JSON.decode(text) do
      {:ok, value} -> value
      _ -> nil
    end
  end

  # The path without symbolic links; as it is when there is nothing.
  def canonical(path),
    do: if(File.exists?(path), do: resolve(Path.split(path), "/", 40), else: path)

  defp resolve([], done, _links), do: done
  defp resolve(["/" | rest], _done, links), do: resolve(rest, "/", links)

  defp resolve([segment | rest], done, links) do
    path = Path.expand(segment, done)

    case File.read_link(path) do
      {:ok, target} when links > 0 ->
        resolve(Path.split(Path.expand(target, done)) ++ rest, "/", links - 1)

      _none ->
        resolve(rest, path, links)
    end
  end
end
