Code.require_file("../extension/chi-orchestrate.ex", __DIR__)
Code.require_file("../extension/chi-orchestrate.tui.ex", __DIR__)
ExUnit.start()

defmodule ChiOrchestrateTest do
  use ExUnit.Case, async: true

  import Chi.Action
  alias Chi.Ext.ChiOrchestrate
  alias Chi.Ext.ChiOrchestrate.{Core, Lock, Work}
  alias Chi.Extension.Test

  setup do
    name = "chi-orchestrate-#{System.pid()}-#{System.unique_integer([:positive])}"
    dir = Path.join(System.tmp_dir!(), name)
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, tmp_dir: dir}
  end

  test "worktrees and UUIDs are stable and independent for same-named repos" do
    one = Core.worktree("/workers", "/a/repo", "demo", "T1")
    two = Core.worktree("/workers", "/b/repo", "demo", "T1")
    refute one == two
    assert String.ends_with?(one, "/demo/t1")

    assert Core.session_id(one) =~
             ~r/^[\da-f]{8}-[\da-f]{4}-8[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/

    refute Core.session_id(one) == Core.session_id(two)
    assert Core.branch("demo", "T1", "Fix: redirect") == "demo/t1-fix-redirect"
  end

  test "requires the exact task ID, retains tracker sections and scopes repo rules" do
    doc =
      "## Goal\n\nOne goal\n\n## Tasks\n\n- T10: Later\n- T2: Now\n\n## Worker rules\n\nBase\n### repo\nLocal\n### other\nRemote\n\n## Workers\n\nOld\n\n## Notes\n\nKeep\n"

    assert {:error, _} = Core.tracker_ready(doc, "T1")
    assert :ok = Core.tracker_ready(doc, "T2")
    assert Core.rules(doc, "/tmp/repo") == "Base\nLocal"

    out =
      Core.workers_table(doc, [
        %{"task" => "T2", "title" => "Title | with pipe", "status" => "working"}
      ])

    assert out =~ "Title \\| with pipe"
    assert out =~ "## Notes\n\nKeep"
    refute out =~ "Old"
  end

  test "reports only finished active-branch turns after the saved cursor" do
    entries = [
      message("1", nil, %{"role" => "user", "content" => "[Coordinator]\nFirst"}),
      response("2", "1", "toolUse", ""),
      response("3", "2", "stop", "Already read"),
      message("4", "3", %{"role" => "user", "content" => "User follow-up"}),
      response("5", "4", "stop", "Old branch"),
      response("6", "4", "stop", "New branch")
    ]

    branch = Core.active_branch(entries)
    assert [%{id: "6", answer: "New branch", wake: false}] = Core.finished_turns(branch, "3")
    assert [%{id: "3", wake: true}, %{id: "6"}] = Core.finished_turns(branch, nil)
  end

  test "rejects ambiguous model names and preserves thinking level" do
    models = [%{provider: "a", id: "model"}, %{provider: "b", id: "model"}]
    assert {:ok, "a/model:high"} = Core.resolve_model("a/model:high", models)
    assert {:error, _} = Core.resolve_model("model", models)
  end

  # -- what sessions have kept -----------------------------------------------------------

  test "an orchestration is found again by its entries, as every version has written them" do
    worker = %{"task" => "T1", "orchestration" => ["/r", "demo"], "status" => "working"}

    branch = [
      entry("mode", %{"home" => "/r", "name" => "demo"}),
      entry("worker", worker),
      entry("worker", %{worker | "orchestration" => ["/r", "other"], "task" => "T9"}),
      entry("worker", %{worker | "status" => "idle"}),
      entry("delivered", 3)
    ]

    mode = Core.saved_mode(branch)
    assert mode == %{"home" => "/r", "name" => "demo"}
    assert Core.saved_workers(branch, mode) == %{"T1" => %{worker | "status" => "idle"}}
    assert Core.saved_deliveries(branch) == MapSet.new([3])
    assert Core.saved_mode(branch ++ [entry("mode", nil)]) == nil
  end

  test "a worker is known by its place and its session" do
    dir = Core.worktree("/workers", "/a/repo", "demo", "T1")
    assert Core.worker?(dir, "/workers", Core.session_id(dir))
    refute Core.worker?(dir, "/workers", "another")
    refute Core.worker?("/workers/x", "/workers", Core.session_id("/workers/x"))
    refute Core.worker?(dir, "/elsewhere", Core.session_id(dir))
  end

  # -- the state ----------------------------------------------------------------------------

  test "a terminal comes: what the session has kept goes on; without one nothing happens", %{
    tmp_dir: dir
  } do
    mode = mode(dir)
    tracker = Core.tracker(mode)
    worker = %{"task" => "T1", "session" => "s1", "orchestration" => [mode["home"], "demo"]}
    branch = [entry("mode", mode), entry("worker", worker), entry("delivered", 3)]

    {:ok, new, actions} = ChiOrchestrate.init(ctx(branch: branch))
    assert Test.jobs(actions) == [] and new.mode == nil
    assert {:reply, {:job, load}, state} = here("main", ctx(), new)
    # a second terminal: nothing begins again, and what it asks for is done in its pane
    assert {:reply, :ok, both, []} = here("other", ctx(client: client("t2")), state)
    pane = &elem(ChiOrchestrate.handle_request(:now, &1, both), 1).pane

    assert {pane.(ctx()), pane.(ctx(client: client("t2"))), pane.(Test.ctx())} ==
             {"main", "other", "other"}

    assert load.(
             Test.job(fn {:call, said} -> tell(self(), said, :ok) end, branch: branch, cwd: dir)
           ) ==
             :ok

    assert_received {:loaded, found}

    assert {:reply, :ok, state, actions} =
             ChiOrchestrate.handle_request({:loaded, found}, ctx(), state)

    assert %{mode: %{"lock" => lock}, workers: %{"T1" => ^worker}, worker_dir: nil} = state

    assert lock == tracker <> ".lock" and File.exists?(lock) and
             state.delivered == MapSet.new([3])

    assert [tools, shown, %{name: :job, data: %{key: "events"}}, timer] = actions
    assert tools == activate_tools(~w(dispatch message_worker close_worker))
    assert shown == status("orchestrate", "orchestrating: demo") and timer == timer(2000, :look)

    assert ChiOrchestrate.terminate(:end, ctx(), state) == []
    refute File.exists?(lock)

    # somebody else has it meanwhile
    File.write!(lock, "#{System.pid()}:other")

    refused = fn
      {:call, said} -> tell(self(), said, :ok)
      {:exec, "ps", args, _} -> system("ps", args)
      {:act, action} -> tell(self(), action, {:ok, nil})
    end

    load.(Test.job(refused, branch: branch, cwd: dir))
    assert_received {:loaded, %{mode: nil, workers: none}} when none == %{}
    warning = notify("demo is already coordinated elsewhere.", level: :warning)
    assert_received ^warning
  end

  test "/orchestrate is for the terminal; off gives the orchestration free", %{tmp_dir: dir} do
    state = coordinating(dir)
    rpc = ctx(client: %{id: "r", kind: "rpc", name: nil})
    warning = &[notify(&1, level: :warning)]

    assert ChiOrchestrate.orchestrate("demo", rpc, state) ==
             {:noreply, state, warning.("/orchestrate needs chi's terminal UI.")}

    assert ChiOrchestrate.orchestrate("demo", ctx(), %{state | worker_dir: "/w"}) ==
             {:noreply, %{state | worker_dir: "/w"},
              warning.("An orchestration worker cannot also coordinate.")}

    {:noreply, off, actions} = ChiOrchestrate.orchestrate(" off ", ctx(), state)
    assert off.mode == nil
    assert Test.names(actions) == [:append_entry, :notify, :deactivate_tools, :status, :job]
    assert ChiOrchestrate.handle_info(:look, ctx(), %{off | looking?: true}) == {:noreply, off}
  end

  test "`rex events` is started once, and again when it has ended", %{tmp_dir: dir} do
    state = coordinating(dir)
    {:noreply, ^state, [again]} = ChiOrchestrate.rex_ended(%{}, ctx(), state)
    assert again == timer(5000, :events)
    {:noreply, ^state, actions} = ChiOrchestrate.handle_info(:events, ctx(), state)
    [start] = Test.jobs(actions)
    play = &fn {:act, %{name: :start_program} = action} -> tell(self(), action, &1) end

    assert start.(Test.job(play.({:ok, nil}), programs: [])) == []
    assert_received %{data: %{command: ["rex", "events", "-s", "main", "--json"]}}
    assert start.(Test.job(play.({:error, "no rex"}), programs: [])) == [again]
    running = [%{id: "events", status: :running}]
    assert start.(Test.job(fn _ -> flunk("started") end, programs: running)) == []

    for other <- [%{state | mode: nil}, %{state | pane: nil}],
        do: assert(ChiOrchestrate.handle_info(:events, ctx(), other) == {:noreply, other, []})
  end

  test "tabs: a change is kept, shown in the table and told when it matters", %{tmp_dir: dir} do
    state = coordinating(dir)

    blocked =
      tab(%{
        "type" => "block_event",
        "payload" => %{
          "name" => "program_status_changed",
          "block_id" => "pane-1",
          "payload" => %{"id" => "", "record" => %{"state" => "blocked"}}
        }
      })

    gone = tab(%{"type" => "window_closed", "payload" => %{"window_id" => "tab-1"}})
    output = &%{program: %{id: "events"}, lines: &1}

    assert {:noreply, next, [kept, said]} =
             ChiOrchestrate.rex_output(output.([blocked, "no json", "{}"]), ctx(), state)

    assert kept ==
             append_entry("chi-orchestrate-worker", %{state.workers["T1"] | "status" => "blocked"})

    assert said == notify("T1 is waiting for input in its Rex tab.", level: :warning)
    assert File.read!(Core.tracker(state.mode)) =~ "| T1 | One | /r | demo/t1 | blocked |"
    # the same again is no news
    assert {:noreply, ^next, []} = ChiOrchestrate.rex_output(output.([blocked]), ctx(), next)
    # what it said last is read at once
    assert {:noreply, _, [_kept, %{name: :job, data: %{key: "look"}}]} =
             ChiOrchestrate.rex_output(output.([gone]), ctx(), next)

    # nobody coordinates here
    off = %{state | mode: nil}
    assert {:noreply, ^off} = ChiOrchestrate.rex_output(output.([blocked]), ctx(), off)
  end

  test "a turn is reported once, and wakes the model only for the coordinator's messages", %{
    tmp_dir: dir
  } do
    state = coordinating(dir)
    turn = %{id: "e5", wake: true, answer: "Done", prompt: "[Coordinator]"}
    worker = state.workers["T1"]

    ask =
      &ChiOrchestrate.handle_request({:turns, &3, &1, %{"file" => {1, 2, 3}}}, ctx(), &2)

    assert {:reply, :ok, next, [_kept, report]} = ask.([turn], state, worker)
    text = "Worker T1 (One):\n\nAfter the coordinator's message:\nDone"
    assert report == send_message("chi-orchestrate-report", text, wake: true, deliver: :follow_up)
    assert next.workers["T1"]["cursor"] == "e5" and next.workers["T1"]["status"] == "reported"
    assert next.seen == %{"file" => {1, 2, 3}}
    assert ask.([], next, worker) == {:reply, :ok, next}

    users = %{turn | id: "e7", wake: false, answer: "", prompt: "hi"}
    assert {:reply, :ok, _, [_kept, report]} = ask.([users], next, worker)
    text = ~s(Worker T1 (One\):\n\nAfter the user said "hi" in the worker tab:\n(no text\))
    assert report == send_message("chi-orchestrate-report", text)

    # the T1 of another orchestration, or none any more
    assert {:reply, :ok, _} = ask.([turn], next, %{worker | "session" => "s9"})
    assert {:reply, :ok, _} = ask.([turn], %{next | mode: nil}, worker)
  end

  test "the look every two seconds: a message for this worker, and what the workers have said", %{
    tmp_dir: dir
  } do
    state = coordinating(dir)
    {:noreply, ^state, [look, again]} = ChiOrchestrate.handle_info(:look, ctx(), state)
    assert again == timer(2000, :look) and look.data.key == "look"
    [look] = Test.jobs([look])

    worker = state.workers["T1"]
    File.mkdir_p!(worker["dir"] <> ".sessions")
    file = Path.join(worker["dir"] <> ".sessions", "x_s1.jsonl")

    lines = [
      message("1", nil, %{"role" => "user", "content" => "[Coordinator] x"}),
      response("2", "1", "stop", "Done")
    ]

    File.write!(file, Enum.map_join(lines, "\n", &JSON.encode!/1))
    File.write!(worker["dir"] <> ".inbox.jsonl", ~s({"seq":1,"text":"a"}\n{"seq":2,"text":"b"}\n))
    now = %{state | worker_dir: worker["dir"], delivered: MapSet.new([1])}

    play = fn now ->
      Test.job(fn
        {:call, :now} -> now
        {:call, said} -> tell(self(), said, :ok)
      end)
    end

    assert look.(play.(now)) == []
    assert_received {:deliver, 2, "b"}
    assert_received {:turns, ^worker, [%{id: "2", answer: "Done"}], %{^file => _} = seen}
    # nothing new
    look.(play.(%{now | seen: seen, worker_dir: nil}))
    refute_received {:turns, _, _, _}
    refute_received {:deliver, _, _}
    closed = put_in(now.workers["T1"]["status"], "closed")
    look.(play.(%{closed | worker_dir: nil}))
    refute_received {:turns, _, _, _}
  end

  test "changes of two jobs do not undo each other; a worker of an orchestration that was left is kept",
       %{tmp_dir: dir} do
    state = coordinating(dir)
    worker = state.workers["T1"]
    change = &ChiOrchestrate.handle_request({:worker, worker, &1}, ctx(), &2)
    {:reply, :ok, state, _} = change.(%{"window" => "tab-2", "status" => "starting"}, state)
    {:reply, :ok, state, _} = change.(%{"cursor" => "e1"}, state)
    assert %{"window" => "tab-2", "status" => "starting", "cursor" => "e1"} = state.workers["T1"]

    for left <- [%{state | mode: nil, workers: %{}}, put_in(state.mode["name"], "other")] do
      left = %{left | workers: %{"T1" => %{"task" => "T1", "session" => "s9"}}}
      assert {:reply, :ok, ^left, [kept]} = change.(%{"window" => "tab-3"}, left)
      assert kept == append_entry("chi-orchestrate-worker", Map.put(worker, "window", "tab-3"))
    end
  end

  test "a worker gets a message once, and has kept that before it sees it" do
    {:ok, state, _} = ChiOrchestrate.init(ctx())

    assert {:reply, :ok, next, [first, second]} =
             ChiOrchestrate.handle_request({:deliver, 2, "Go on"}, ctx(), state)

    assert first == append_entry("chi-orchestrate-delivered", 2)
    assert second == send_user_message("[Coordinator]\n\nGo on", deliver: :follow_up)
    assert 2 in next.delivered
  end

  test "the coordinator edits its tracker and nothing else", %{tmp_dir: dir} do
    state = coordinating(dir)
    tracker = Core.tracker(state.mode)
    File.ln_s!(tracker, Path.join(dir, "link.md"))
    gate = &ChiOrchestrate.guard_edit(%{tool_name: &1, input: %{"path" => &2}}, ctx(cwd: dir), &3)

    assert {:noreply, _} = gate.("edit", tracker, state)
    assert {:noreply, _} = gate.("edit", "link.md", state)
    assert {:reply, {:block, "Orchestrator mode" <> _}, _} = gate.("write", tracker, state)
    assert {:reply, {:block, _}, _} = gate.("edit", "lib/a.ex", state)
    assert {:noreply, _} = gate.("bash", "", state)
    assert {:noreply, _} = gate.("edit", "lib/a.ex", %{state | mode: nil})
  end

  test "the prompt has its section while it coordinates", %{tmp_dir: dir} do
    state = coordinating(dir)

    assert {:reply, {:ok, %{sections: %{"orchestrator" => "You coordinate demo." <> _}}}, ^state} =
             ChiOrchestrate.prompt(%{}, ctx(), state)

    off = %{state | mode: nil}
    assert ChiOrchestrate.prompt(%{}, ctx(), off) == {:noreply, off}
  end

  # -- the lock --------------------------------------------------------------------------------

  test "one coordinator: another one, a dead one, itself", %{tmp_dir: dir} do
    mode = mode(dir)
    lock = Core.tracker(mode) <> ".lock"
    # (the real `ps`)
    job = &Test.job(fn {:exec, "ps", args, _} -> system("ps", args) end, session: %{id: &1})

    assert {:ok, %{"lock" => ^lock, "owner" => owner} = held} = Lock.acquire(job.("one"), mode)
    assert File.read!(lock) == owner and owner == "#{System.pid()}:one"
    # after a crash, when it was not given back
    assert {:ok, ^held} = Lock.acquire(job.("one"), mode)
    assert {:error, "demo is already coordinated elsewhere."} = Lock.acquire(job.("two"), mode)

    # what is somebody else's stays
    Lock.release(%{held | "owner" => "1:x"})
    assert File.exists?(lock)
    Lock.release(held)
    refute File.exists?(lock)

    {pid, 0} = System.cmd("sh", ["-c", "echo $$"])
    File.write!(lock, String.trim(pid) <> ":gone")
    assert {:ok, %{"owner" => _}} = Lock.acquire(job.("two"), mode)

    # not dead as long as nobody says so
    File.write!(lock, String.trim(pid) <> ":gone")
    unknown = Test.job(fn _ -> {:error, "no ps"} end, session: %{id: "three"})
    assert {:error, _} = Lock.acquire(unknown, mode)
    File.write!(lock, "nonsense")
    assert {:error, _} = Lock.acquire(job.("three"), mode)

    assert Enum.sort(File.ls!(Path.dirname(lock))) ==
             ["demo", "demo.md", "demo.md.lock", ".gitignore"] |> Enum.sort()
  end

  # -- the tools ---------------------------------------------------------------------------------

  test "dispatch: a worktree, the brief, a tab, and the worker is known before the tab is there",
       %{tmp_dir: dir} do
    {now, job} = tools(dir)
    args = %{"task_id" => " t2 ", "title" => "Fix it", "brief" => "Do it"}
    assert {:ok, "T2 started in a Rex tab on demo/t2-fix-it."} = Work.dispatch(job, args, now)

    assert_received {:git,
                     [
                       "-C",
                       _,
                       "worktree",
                       "add",
                       "--no-track",
                       "-b",
                       "demo/t2-fix-it",
                       place,
                       "HEAD"
                     ]}

    assert_received {:worker,
                     %{
                       "task" => "T2",
                       "status" => "queued",
                       "dir" => ^place,
                       "model" => "p/m:high"
                     } = worker, none}
                    when none == %{}

    assert_received {:rex,
                     [
                       "window",
                       "new",
                       "-s",
                       "main",
                       "T2 Fix it",
                       "-c",
                       ^place,
                       "--focus=false",
                       "--json",
                       "--",
                       "chi",
                       "-e",
                       file | rest
                     ]}

    assert Path.basename(file) == "chi-orchestrate.ex" and File.exists?(file)

    assert rest == [
             "--session-dir",
             place <> ".sessions",
             "--session-id",
             worker["session"],
             "--model",
             "p/m:high"
           ]

    assert_received {:worker, ^worker,
                     %{"window" => "tab-7", "pane" => "pane-7", "status" => "starting"}}

    assert [%{"seq" => 1, "text" => text}] =
             place |> Kernel.<>(".inbox.jsonl") |> File.stream!() |> Enum.map(&JSON.decode!/1)

    assert text =~ "Do it\n\nYou are worker T2 (Fix it) in #{place}"
    assert text =~ "Always test."
  end

  test "dispatch refuses before it does anything", %{tmp_dir: dir} do
    {now, job} = tools(dir)
    args = %{"task_id" => "T2", "title" => "Fix it", "brief" => "Do it"}

    refused = fn args, now ->
      {:error, text} = Work.dispatch(job, args, now)
      text
    end

    assert refused.(%{args | "task_id" => "2"}, now) =~ "Give a task ID"
    assert refused.(%{args | "task_id" => "T1"}, now) =~ "already has a recorded worker"
    assert refused.(%{args | "task_id" => "T8"}, now) =~ "Add T8 to the tracker"
    assert refused.(args, %{now | pane: nil}) =~ "inside a Rex pane"
    assert refused.(Map.put(args, "after", "T8"), now) =~ "dependency must be"
    assert refused.(Map.put(args, "model", "nothing"), now) =~ "Unknown or ambiguous model"
    refute_received {:worker, _, _}
    refute_received {:rex, _}
  end

  test "message_worker opens the worker again when its tab is gone; close_worker keeps what is not saved",
       %{tmp_dir: dir} do
    {now, job} = tools(dir)
    File.mkdir_p!(now.workers["T1"]["dir"])
    ask = %{"task_id" => "T1", "message" => "And?"}
    assert {:ok, "Queued a message for T1."} = Work.message(job, ask, now)
    gone = put_in(now.workers["T1"]["window"], "tab-0")
    assert {:ok, "T1 started in a Rex tab" <> _} = Work.message(job, ask, gone)

    lines =
      File.read!(now.workers["T1"]["dir"] <> ".inbox.jsonl") |> String.split("\n", trim: true)

    assert Enum.map(lines, &JSON.decode!(&1)["seq"]) == [1, 2]

    Process.put(:dirty, " M a")

    assert {:error, "The worker has uncommitted" <> _} =
             Work.close(job, %{"task_id" => "T1"}, now)

    Process.put(:state, "working")
    assert {:error, "The worker may be busy" <> _} = Work.close(job, %{"task_id" => "T1"}, now)
    refute_received {:rex, ["window", "close" | _]}

    assert {:ok, "Closed T1; branch demo/t1 and its session were kept."} =
             Work.close(job, %{"task_id" => "T1", "force" => true}, now)

    assert_received {:rex, ["window", "close", "-s", "main", "tab-1"]}
    assert_received {:git, ["-C", "/r", "worktree", "remove", "--force", _]}
    assert_received {:worker, %{"task" => "T1"}, %{"status" => "closed"}}
  end

  test "Escape while the worktree is made takes it back, but not one of a worker", %{tmp_dir: dir} do
    {now, job} = tools(dir)
    args = %{"task_id" => "T2", "title" => "Fix it", "brief" => "Do it"}
    assert {:ok, _} = Work.dispatch(job, args, now)
    assert_received {:on_abort, take_back}
    assert_received {:git, ["-C", repo, "worktree", "add", _, "-b", _, place, "HEAD"]}
    # the worker has its brief
    assert take_back.(job) == []
    refute_received {:git, ["-C", _, "worktree", "remove" | _]}

    File.rm!(place <> ".inbox.jsonl")
    said = "Not dispatched: demo/t2-fix-it and its worktree were taken back."
    assert take_back.(job) == [notify(said)]
    assert_received {:git, ["-C", ^repo, "worktree", "remove", "--force", ^place]}
    # only as it was made
    assert_received {:git, ["-C", ^repo, "update-ref", "-d", "refs/heads/demo/t2-fix-it", "c0"]}
  end

  test "a tool needs an orchestration" do
    off = Test.job(fn {:call, :now} -> %{mode: nil} end)
    work = fn _job, args, _now -> args end
    assert ChiOrchestrate.run_tool(%{}, off, work) == {:error, "Start with /orchestrate <name>."}
    on = Test.job(fn {:call, :now} -> %{mode: %{}} end)
    assert ChiOrchestrate.run_tool({:ok, "Done"}, on, work) == {:ok, "Done"}
    assert ChiOrchestrate.run_tool({:error, :enoent}, on, work) == {:error, "enoent"}
  end

  test "a path without its links", %{tmp_dir: dir} do
    dir = Work.canonical(dir)
    File.mkdir_p!(Path.join(dir, "real/below"))
    File.ln_s!("real", Path.join(dir, "link"))
    File.ln_s!("loop", Path.join(dir, "loop"))
    assert Work.canonical(Path.join(dir, "link/below")) == Path.join(dir, "real/below")
    assert Work.canonical(Path.join(dir, "link/not/there")) == Path.join(dir, "link/not/there")
    assert Work.canonical(Path.join(dir, "loop")) == Path.join(dir, "loop")
  end

  test "the terminal's part says that it is there, again after a crash of the other part" do
    alias Chi.TUI.Extension.Test, as: Terminal

    assert {:ok, nil, [_observer, %{name: :request} = here]} =
             ChiOrchestrate.TUI.init(Terminal.ctx())

    again = &ChiOrchestrate.TUI.restarted(%{status: &1}, Terminal.ctx(), nil)
    assert again.(:restarted) == {:noreply, nil, [here]}
    assert again.(:gone) == {:noreply, nil}
  end

  # -- helpers ---------------------------------------------------------------------------------

  defp ctx(options \\ []),
    do: Test.ctx(Keyword.merge([client: client("t")], options))

  defp client(id), do: %{id: id, kind: "tui", name: nil}

  defp here(pane, ctx, state),
    do: ChiOrchestrate.handle_request(%{"pane" => pane}, ctx, state)

  defp entry(type, data),
    do: %{type: :custom, custom_type: "chi-orchestrate-" <> type, data: data}

  defp tab(event), do: JSON.encode!(%{type: "session_event", payload: %{event: event}})

  defp mode(dir) do
    mode = %{"home" => Work.canonical(dir), "name" => "demo"}
    :ok = Work.make_tracker(mode)
    mode
  end

  defp coordinating(dir) do
    mode = mode(dir)

    worker = %{
      "task" => "T1",
      "title" => "One",
      "repo" => "/r",
      "branch" => "demo/t1",
      "status" => "starting",
      "window" => "tab-1",
      "pane" => "pane-1",
      "dir" => Path.join(mode["home"], "workers/t1"),
      "session" => "s1",
      "model" => nil,
      "orchestration" => [mode["home"], "demo"]
    }

    {:ok, state, _} = ChiOrchestrate.init(ctx())
    %{state | panes: %{"t" => "main"}, pane: "main", mode: mode, workers: %{"T1" => worker}}
  end

  defp tell(pid, said, answer) do
    send(pid, said)
    answer
  end

  # What a tool gets: the state, and a job with a Git and a Rex that say yes.
  defp tools(dir) do
    state = coordinating(dir)
    path = Core.tracker(state.mode)

    doc =
      File.read!(path)
      |> String.replace("_Not set yet._", "A goal")
      |> String.replace("## Tasks", "## Tasks\n\n- T1: One\n- T2: Two")
      |> String.replace("## Worker rules", "## Worker rules\n\nAlways test.")

    File.write!(path, doc)
    me = self()

    play = fn
      {:call, {:worker, _, _} = said} -> tell(me, said, :ok)
      {:on_abort, _fun} = said -> tell(me, said, :ok)
      # (nobody waits for this job: here it runs at once)
      {:act, %{name: :job, data: %{fun: fun}}} -> tell(me, fun.(Process.get(:job)), {:ok, nil})
      {:exec, "git", args, _} -> tell(me, {:git, args}, git(args, state.mode["home"]))
      {:exec, "rex", args, _} -> tell(me, {:rex, args}, rex(args))
    end

    options = [
      cwd: dir,
      env: %{"CHI_ORCHESTRATE_ROOT" => Path.join(dir, "workers")},
      model: %{provider: "p", id: "m"},
      thinking_level: :high,
      models: [%{type: :chat, ready?: true, provider: "p", id: "m"}]
    ]

    Process.put(:job, Test.job(play, options))
    {state, Process.get(:job)}
  end

  defp git(args, home) do
    cond do
      "--show-toplevel" in args -> said(home <> "\n")
      "symbolic-ref" in args -> {:ok, %{code: 1, stdout: "", stderr: ""}}
      "status" in args -> said(Process.get(:dirty, ""))
      "rev-parse" in args -> said("c0\n")
      true -> said("")
    end
  end

  defp rex(["window", "new" | _]), do: said(~s({"window_id":"tab-7","block_ids":["pane-7"]}))
  defp rex(["window", "ls" | _]), do: said(~s([{"window_id":"tab-1"}]))
  defp rex(["window", "close" | _]), do: said("")

  defp rex(["block", "call" | _]),
    do: said(~s({"records":[{"app":"chi","state":"#{Process.get(:state, "idle")}"}]}))

  defp said(text), do: {:ok, %{code: 0, stdout: text, stderr: ""}}

  defp system(program, args) do
    {out, code} = System.cmd(program, args)
    {:ok, %{code: code, stdout: out, stderr: ""}}
  end

  defp message(id, parent, body),
    do: %{"type" => "message", "id" => id, "parentId" => parent, "message" => body}

  defp response(id, parent, reason, text),
    do:
      message(id, parent, %{
        "role" => "assistant",
        "stopReason" => reason,
        "content" => [%{"type" => "text", "text" => text}]
      })
end
