Code.require_file("../extension/chi-orchestrate.ex", __DIR__)
Code.require_file("../extension/chi-orchestrate.tui.ex", __DIR__)
ExUnit.start()

defmodule ChiOrchestrateTest do
  use ExUnit.Case, async: true

  import Chi.Action
  alias Chi.Ext.ChiOrchestrate
  alias Chi.Ext.ChiOrchestrate.{Core, Lock, Tab, Work}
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

  test "reports only finished answers after the saved cursor" do
    entries = [
      message("1", nil, %{"role" => "user", "content" => "[Coordinator]\nFirst"}),
      response("2", "1", "toolUse", ""),
      response("3", "2", "stop", "Already read"),
      message("4", "3", %{"role" => "user", "content" => "User follow-up"}),
      response("5", "4", "stop", "Old branch"),
      response("6", "4", "stop", "New branch")
    ]

    # (in the order in which it was written)
    entries = Enum.map(entries, &Core.entry/1)

    assert [%{id: "5"}, %{id: "6", answer: "New branch", wake: false}] =
             Core.answers(entries, "3")

    assert [%{id: "3", wake: true}, %{id: "5"}, %{id: "6"}] = Core.answers(entries, nil)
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
    assert Core.worker(dir, "/workers", Core.session_id(dir)) == {:tab, dir}
    assert Core.worker(dir, "/workers", "another") == :session
    assert Core.worker("/workers/x", "/workers", Core.session_id("/workers/x")) == nil
    assert Core.worker(dir, "/elsewhere", Core.session_id(dir)) == nil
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

    assert load.(
             Test.job(fn {:call, said} -> tell(self(), said, :ok) end, branch: branch, cwd: dir)
           ) ==
             :ok

    assert_received {:loaded, found}

    assert {:reply, :ok, state, actions} =
             ChiOrchestrate.handle_request({:loaded, found}, ctx(), state)

    assert %{mode: %{"lock" => lock}, workers: %{"T1" => ^worker}, worker: nil} = state
    # a second terminal: nothing is loaded again
    assert {:reply, :ok, _, [%{name: :job}]} = here("other", ctx(client: client("t2")), state)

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

    assert_received %{
      name: :notify,
      data: %{text: "demo is already coordinated elsewhere" <> how}
    }

    assert how =~ "by session other (process #{System.pid()})" and how =~ "chi --session other"
  end

  test "/orchestrate is for the terminal; off gives the orchestration free", %{tmp_dir: dir} do
    state = coordinating(dir)
    rpc = ctx(client: %{id: "r", kind: "rpc", name: nil})
    warning = &[notify(&1, level: :warning)]

    assert ChiOrchestrate.orchestrate("demo", rpc, state) ==
             {:noreply, state, warning.("/orchestrate needs chi's terminal UI.")}

    assert ChiOrchestrate.orchestrate("demo", ctx(), %{state | worker: :session}) ==
             {:noreply, %{state | worker: :session},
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

    play =
      &fn
        {:act, %{name: :start_program} = action} -> tell(self(), action, &1)
      end

    # (and what has happened before it began is asked for)
    asks = [%{name: :job, data: %{key: "mind"}}]
    assert ^asks = shape(start.(Test.job(play.({:ok, nil}), programs: [])))
    assert_received %{data: %{command: ["rex", "events", "-s", "main", "--json"]} = data}
    assert Map.has_key?(data, :helper) == helpers?()
    assert start.(Test.job(play.({:error, "no rex"}), programs: [])) == [again]
    running = [%{id: "events", status: :running}]
    assert ^asks = shape(start.(Test.job(fn _ -> flunk("started") end, programs: running)))

    off = %{state | mode: nil}
    assert ChiOrchestrate.handle_info(:events, ctx(), off) == {:noreply, off, []}
  end

  defp shape(jobs),
    do: for(%{name: name, data: %{key: key}} <- jobs, do: %{name: name, data: %{key: key}})

  # Whether this chi knows them; one from before starts a program like others.
  defp helpers? do
    start_program("x", "true", helper: true)
    true
  rescue
    ArgumentError -> false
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

    # (it has written, so it may be at work)
    assert {:reply, :ok, next, [report, mind]} = ask.([turn], state, worker)
    assert mind.data.key == "mind"
    text = "Worker T1 (One):\n\nAfter the coordinator's message:\nDone"

    assert report ==
             send_message("chi-orchestrate-report", text,
               wake: true,
               details: %{"workers" => [Core.told(next.workers["T1"])]}
             )

    assert next.workers["T1"]["cursor"] == "e5" and next.workers["T1"]["status"] == "reported"
    assert next.seen == %{"file" => {1, 2, 3}}
    assert ask.([], next, worker) == {:reply, :ok, next, [mind]}

    users = %{turn | id: "e7", wake: false, answer: "", prompt: "hi"}
    assert {:reply, :ok, _, [report, ^mind]} = ask.([users], next, worker)
    text = ~s(Worker T1 (One\):\n\nAfter the user said "hi" in the worker tab:\n(no text\))

    assert %{text: ^text, wake: false, details: %{"workers" => [%{"cursor" => "e7"}]}} =
             report.data

    # the T1 of another orchestration, or none any more
    assert {:reply, :ok, _, []} = ask.([turn], next, %{worker | "session" => "s9"})
    assert {:reply, :ok, _, []} = ask.([turn], %{next | mode: nil}, worker)
  end

  test "the look every two seconds: a message for this worker, and what the workers have said", %{
    tmp_dir: dir
  } do
    state = coordinating(dir)

    {:noreply, state, [look, again, mind, _shown]} =
      ChiOrchestrate.handle_info(:look, ctx(), state)

    assert again == timer(2000, :look) and look.data.key == "look" and mind.data.key == "mind"
    # nobody is at work
    done = put_in(state.workers["T1"]["status"], "done")
    assert {:noreply, ^done, [_look, ^again]} = ChiOrchestrate.handle_info(:look, ctx(), done)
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
    now = %{state | worker: {:tab, worker["dir"]}, delivered: MapSet.new([1])}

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
    look.(play.(%{now | seen: seen, worker: nil}))
    refute_received {:turns, _, _, _}
    refute_received {:deliver, _, _}
    closed = put_in(now.workers["T1"]["status"], "closed")
    look.(play.(%{closed | worker: nil}))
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

  # -- windows come and go ------------------------------------------------------------------------

  test "the pane is that of the window that asks, else of the last one in Rex that is there", %{
    tmp_dir: dir
  } do
    state = coordinating(dir)
    {:reply, :ok, state, _} = here("two", ctx(client: client("t2")), state)
    ghostty = [client: client("g"), clients: Enum.map(["t", "t2", "g"], &client/1)]
    {:reply, :ok, state, _} = here(nil, ctx(ghostty), state)
    pane = &elem(ChiOrchestrate.handle_request(:now, ctx(&1), state), 1).pane

    assert pane.([]) == "main"
    assert pane.(client: client("t2")) == "two"
    assert pane.(ghostty) == "two"
    # it has left; what it began goes on in one that is there
    assert pane.(client: client("t2"), clients: [client("t"), client("g")]) == "main"
    assert pane.(client: client("g"), clients: [client("g")]) == nil
    assert pane.(clients: []) == nil
  end

  test "a window that left before the session was looked at: the next one looks" do
    {:ok, state, _} = ChiOrchestrate.init(ctx())
    {:reply, {:job, _stopped}, state} = here("one", ctx(), state)
    assert {:reply, {:job, _load}, _} = here("two", ctx(client: client("t2")), state)
  end

  test "a worker at work is shown, with a window in Rex and without, and only then", %{
    tmp_dir: dir
  } do
    state = coordinating(dir)
    gone = ctx(client: nil, clients: [])
    {:noreply, ^state, actions} = ChiOrchestrate.windows_changed(%{}, gone, state)
    # (`rex events` may go on: it holds nothing)
    assert [%{name: :job, data: %{key: "mind"}}] = actions
    [mind] = Test.jobs(actions)

    # `slept` is told how often
    play = fn ctx, slept ->
      Test.job(fn
        {:call, request} ->
          reply = ChiOrchestrate.handle_request(request, ctx, Process.get(:held))
          Process.put(:held, elem(reply, 2))
          elem(reply, 1)

        {:exec, "rex", args, _} ->
          tell(self(), :asked, rex(args))

        {:progress, text} ->
          tell(self(), {:progress, text}, :ok)

        {:sleep, 2000} ->
          slept.(Process.put(:slept, Process.get(:slept, 1) + 1) || 1)
          :ok
      end)
    end

    for ctx <- [gone, ctx()] do
      # only Rex knows that it is done: that is asked for at times
      Process.put(:held, state)
      Process.put(:state, "working")
      Process.delete(:slept)
      assert mind.(play.(ctx, &if(&1 == 2, do: Process.put(:state, "done")))) == []
      assert flushed() == [:asked] ++ List.duplicate({:progress, "T1 at work"}, 8) ++ [:asked]
      assert Process.get(:held).workers["T1"]["status"] == "done"

      # `rex events` has said so
      Process.put(:held, state)
      Process.put(:state, "working")
      Process.delete(:slept)
      done = fn _ -> Process.put(:held, put_in(state.workers["T1"]["status"], "done")) end
      assert mind.(play.(ctx, done)) == []
      assert flushed() == [:asked, {:progress, "T1 at work"}]

      # nobody coordinates here any more
      Process.put(:held, %{state | mode: nil})
      assert mind.(play.(ctx, & &1)) == [] and flushed() == []
    end

    # its tab is closed, and Rex tells nobody: that is no work
    Process.put(:held, state)
    close("pane-1")
    assert mind.(play.(gone, & &1)) == []
    assert flushed() == [:asked]
    assert Process.get(:held).workers["T1"]["status"] == "gone"
  end

  defp flushed do
    receive do
      said when said == :asked or elem(said, 0) == :progress -> [said | flushed()]
    after
      0 -> []
    end
  end

  test "without a window: what the worker's own pane can do is done, else nothing", %{
    tmp_dir: dir
  } do
    {now, job} = tools(dir)
    now = %{now | pane: nil}
    File.mkdir_p!(now.workers["T1"]["dir"])
    inbox = now.workers["T1"]["dir"] <> ".inbox.jsonl"
    ask = %{"task_id" => "T1", "message" => "And?"}
    assert {:ok, "Queued a message for T1."} = Work.message(job, ask, now)
    assert File.read!(inbox) =~ "And?"
    File.rm!(inbox)

    close("pane-1")
    assert {:error, "No Rex window is attached" <> _} = Work.message(job, ask, now)

    for force <- [true, false] do
      assert {:error, "No Rex window is attached" <> _} =
               Work.close(job, %{"task_id" => "T1", "force" => force}, now)
    end

    closed = put_in(now.workers["T1"]["status"], "closed")
    assert {:error, "No Rex window is attached" <> _} = Work.message(job, ask, closed)
    refute File.exists?(inbox)
    refute_received {:git, ["-C", _, "worktree" | _]}

    open("pane-1")
    assert {:ok, "Closed T1;" <> _} = Work.close(job, %{"task_id" => "T1"}, now)
    assert_received {:rex, ["window", "close", "-s", "pane-1", "tab-1"]}
  end

  test "only what Rex does not find is gone; a slow Rex, or none, changes nothing" do
    job = Test.job(fn {:exec, "rex", args, _} -> rex(args) end)
    state = fn -> Tab.tab_state(job, "pane-1", "pane-1") end
    Process.put(:state, "working")
    assert state.() == "working"

    for how <- no_answers() do
      fails("pane-1", how)
      assert state.() == "unknown"
    end

    fails("pane-1", nil)
    close("pane-1")
    assert state.() == "gone"
  end

  test "a tab that could not be checked is not taken for closed, also when the window's Rex does not list it",
       %{tmp_dir: dir} do
    {now, job} = tools(dir)
    File.mkdir_p!(now.workers["T1"]["dir"])
    # (the window is in another session of Rex)
    Process.put(:tabs, %{"main" => "tab-9"})

    for how <- no_answers(), now <- [now, %{now | pane: nil}], force <- [true, false] do
      fails("pane-1", how)

      assert {:error, text} = Work.close(job, %{"task_id" => "T1", "force" => force}, now)
      assert text =~ "couldn't be checked" and text =~ "Nothing was changed."
    end

    # the worker's own pane answers, the window's does not
    fails("main", {:error, :timeout})
    close("pane-1")
    assert {:error, _} = Work.close(job, %{"task_id" => "T1", "force" => true}, now)
    refute_received {:git, ["-C", _, "worktree" | _]}
    refute_received {:rex, ["window", "close" | _]}
    refute_received {:worker, _, _}
  end

  test "the worker's pane is closed: its tab may have another one, which only a window's list says",
       %{tmp_dir: dir} do
    {now, job} = tools(dir)
    File.mkdir_p!(now.workers["T1"]["dir"])
    close("pane-1")
    task = %{"task_id" => "T1"}

    assert {:error, text} = Work.close(job, Map.put(task, "force", true), %{now | pane: nil})
    assert text =~ "may have other panes" and text =~ "Nothing was changed."
    # it was split, and is still there
    assert {:error, "The worker may be busy" <> _} = Work.close(job, task, now)
    refute_received {:git, ["-C", _, "worktree" | _]}
    # it is not
    Process.put(:tabs, %{"main" => "tab-9"})
    assert {:ok, "Closed T1;" <> _} = Work.close(job, task, now)
    refute_received {:rex, ["window", "close" | _]}
  end

  test "a worker whose tab is not known: opened again, but its worktree is not removed", %{
    tmp_dir: dir
  } do
    {now, job} = tools(dir)
    place = now.workers["T1"]["dir"]
    force = %{"task_id" => "T1", "force" => true}
    Process.put(:tabs, %{"main" => "tab-9"})

    # (the launch had no clear answer; a record without a pane)
    for unknown <- [["window", "pane"], ["pane"]] do
      now = update_in(now.workers["T1"], &Map.drop(&1, unknown))
      File.mkdir_p!(place)
      assert {:error, text} = Work.close(job, force, now)
      assert text =~ "isn't known" and text =~ "Nothing was changed."
      refute_received {:git, ["-C", _, "worktree" | _]}
      ask = %{"task_id" => "T1", "message" => "And?"}
      assert {:ok, "T1 started" <> _} = Work.message(job, ask, now)
      # the user has removed it: nothing can be lost
      File.rm_rf!(place)
      assert {:ok, "Closed T1;" <> _} = Work.close(job, force, now)
    end

    # without a pane, but the window's Rex has the tab
    Process.put(:tabs, %{})
    now = update_in(now.workers["T1"], &Map.delete(&1, "pane"))
    assert {:ok, "Closed T1;" <> _} = Work.close(job, force, now)
    assert_received {:rex, ["window", "close", "-s", "main", "tab-1"]}
  end

  test "a worker's tab in another session of Rex than the window's is not taken for closed", %{
    tmp_dir: dir
  } do
    {now, job} = tools(dir)
    Process.put(:tabs, %{"main" => "tab-9", "pane-1" => "tab-1"})
    Process.put(:state, "working")
    assert {:error, "The worker may be busy" <> _} = Work.close(job, %{"task_id" => "T1"}, now)

    # its pane was moved
    Process.put(:tabs, %{"main" => "tab-1", "pane-1" => "tab-9"})
    force = %{"task_id" => "T1", "force" => true}
    assert {:error, "The pane of T1 is there" <> _} = Work.close(job, force, now)
    refute_received {:git, ["-C", _, "worktree" | _]}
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

    assert {:error, "demo is already coordinated elsewhere" <> _} =
             Lock.acquire(job.("two"), mode)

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
    # one that was killed in this chi, which goes on: known only after a takeover
    File.write!(lock, "#{System.pid()}:killed")
    assert {:error, _} = Lock.acquire(job.("two"), mode)
    assert {:error, _} = Lock.acquire(job.("two"), mode, "another")
    assert {:ok, held} = Lock.acquire(job.("two"), mode, "killed")
    Lock.release(held)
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
                       "env",
                       "CHI_BACKGROUND=0",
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
    assert refused.(args, %{now | pane: nil}) =~ "No Rex window is attached"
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
    close("pane-1")
    gone = put_in(now.workers["T1"]["window"], "tab-0")
    assert {:ok, "T1 started in a Rex tab" <> _} = Work.message(job, ask, gone)

    lines =
      File.read!(now.workers["T1"]["dir"] <> ".inbox.jsonl") |> String.split("\n", trim: true)

    assert Enum.map(lines, &JSON.decode!(&1)["seq"]) == [1, 2]

    open("pane-1")
    Process.put(:dirty, " M a")

    assert {:error, "The worker has uncommitted" <> _} =
             Work.close(job, %{"task_id" => "T1"}, now)

    Process.put(:state, "working")
    assert {:error, "The worker may be busy" <> _} = Work.close(job, %{"task_id" => "T1"}, now)
    refute_received {:rex, ["window", "close" | _]}

    assert {:ok, "Closed T1; branch demo/t1 and its session were kept."} =
             Work.close(job, %{"task_id" => "T1", "force" => true}, now)

    assert_received {:rex, ["window", "close", "-s", "pane-1", "tab-1"]}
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

  # -- workers in sessions of this chi -----------------------------------------------------------

  test "a session's answers: each since the last one told, whoever has asked, on whatever branch" do
    said = &%{id: &1, type: :user, text: &2}
    answer = &%{id: &1, type: :assistant, stop_reason: &2, text: &3}

    entries = [
      said.("1", "[Coordinator]\n\nFirst"),
      answer.("2", :tool_use, "I look"),
      answer.("3", :stop, "Done"),
      said.("4", "[Coordinator]\n\nMore"),
      answer.("5", :error, ""),
      said.("6", "go on"),
      answer.("7", :stop, "Both"),
      # (a program of its own has woken it)
      answer.("8", :length, "The tests are green"),
      said.("9", "hi"),
      answer.("10", :aborted, "half")
    ]

    assert [
             %{id: "3", wake: true, answer: "Done"},
             %{id: "7", wake: true, prompt: "go on", answer: "Both"},
             %{id: "8", wake: true, prompt: nil}
           ] = Core.answers(entries, nil)

    assert [%{id: "8"}] = Core.answers(entries, "7")
    assert Core.answers(entries, "8") == []
    # (what is told twice is better than what is never told)
    assert length(Core.answers(entries, "gone")) == 3

    assert [%{answer: long}] =
             Core.answers([answer.("1", :stop, String.duplicate("x", 9000))], nil)

    assert String.length(long) == 6000
  end

  test "how far a session's reports have come is kept with them alone; records of before are tabs" do
    session = %{
      "task" => "T1",
      "orchestration" => ["/r", "demo"],
      "kind" => "session",
      "status" => "working"
    }

    kept = entry("worker", Core.kept(Map.put(session, "cursor", "e9")))
    refute Map.has_key?(kept.data, "cursor")

    report = %{
      type: :custom_message,
      custom_type: "chi-orchestrate-report",
      text: "…",
      details: %{
        "workers" => [Core.told(%{session | "status" => "idle"} |> Map.put("cursor", "e5"))]
      }
    }

    of_a_tab = %{report | details: nil}
    mode = %{"home" => "/r", "name" => "demo"}
    workers = &Core.saved_workers(&1, mode)["T1"]

    assert workers.([kept, report, of_a_tab]) ==
             Map.merge(session, %{"cursor" => "e5", "status" => "idle"})

    assert workers.([kept, report, kept]) == Map.put(session, "cursor", "e5")
    assert Core.kind(session) == "session" and Core.kind(%{"task" => "T1"}) == "tab"
    assert Core.workers_table("", [session]) =~ "| working (session) |"
  end

  test "the model of a worker, as sessions take it" do
    assert Core.model_options("p/m:high") == [model: "p/m", thinking_level: :high]
    assert Core.model_options("p/m:8b") == [model: "p/m:8b"]
    assert Core.model_options("p/m:8b:off") == [model: "p/m:8b", thinking_level: :off]
    assert Core.model_options(nil) == []
  end

  test "dispatch as a session: the same worktree and brief, no tab, and it cannot dispatch", %{
    tmp_dir: dir
  } do
    {now, job} = inside(dir, sessions: [opened("demo/T2", :working)])
    args = %{"task_id" => "T2", "title" => "Fix it", "brief" => "Do it"}
    assert {:ok, "T2 started in a session of this chi" <> _} = Work.dispatch(job, args, now)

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

    assert_received {:worker, %{"kind" => "session", "status" => "queued"} = worker, _}
    # (it may be done before anything else is noted)
    assert_received {:worker, ^worker, %{"status" => "working"}}
    assert_received {:act, %{name: :open_session, data: open}}
    assert_received {:worker, ^worker, %{"file" => "/s/demo/T2.jsonl"}}

    assert %{id: "demo/T2", cd: ^place, name: "T2 Fix it", model: model, thinking_level: :high} =
             open

    assert model == {"p", "m"}

    assert open.without_tools == ~w(dispatch message_worker close_worker)
    assert "[Coordinator]\n\nDo it\n\nYou are worker T2 (Fix it) in " <> rest = open.prompt
    assert rest =~ "Always test."
    refute Map.has_key?(open, :beside)
    refute_received {:rex, _}

    # the coordinator can say it for one task, and the setting is only the default
    assert {:ok, "T3 started in a Rex tab" <> _} =
             Work.dispatch(job, %{args | "task_id" => "T3"} |> Map.put("worker", "tab"), now)

    assert_received {:worker, %{"kind" => "tab"}, _}
  end

  test "a session is started only where it outlives the window", %{tmp_dir: dir} do
    args = %{"task_id" => "T2", "title" => "Fix it", "brief" => "Do it", "worker" => "session"}
    {now, job} = inside(dir, background?: false)
    assert {:error, "This chi doesn't run in the background" <> _} = Work.dispatch(job, args, now)
    ask = %{"task_id" => "T1", "message" => "And?"}
    assert {:error, "This chi doesn't run in the background" <> _} = Work.message(job, ask, now)

    {now, job} = inside(dir, session: %{id: "co", file: nil})
    assert {:error, "This session is not saved" <> _} = Work.dispatch(job, args, now)
    refute_received {:git, ["-C", _, "worktree" | _]}
    refute_received {:act, _}
  end

  test "a session that could not be opened keeps its brief for the next try", %{tmp_dir: dir} do
    {now, job} = inside(dir, acts: {:error, "20 sessions are open"})
    args = %{"task_id" => "T2", "title" => "Fix it", "brief" => "Do it"}
    assert {:ok, "Worktree and brief are ready, but" <> text} = Work.dispatch(job, args, now)
    assert text =~ "20 sessions are open" and text =~ "Retry with message_worker"
    assert_received {:worker, %{"task" => "T2"} = worker, %{"status" => "working"}}
    assert_received {:worker, ^worker, %{"status" => "queued"}}
    flush()

    now = put_in(now.workers["T2"], worker)
    ask = %{"task_id" => "T2", "message" => "Now"}
    assert {:ok, "Worktree and brief" <> _} = Work.message(job, ask, now)
    assert_received {:act, %{name: :open_session, data: %{prompt: prompt}}}
    assert prompt =~ "Do it" and prompt =~ "Now"
  end

  test "a message for a session: at work, at rest, what it never got; its worktree is gone", %{
    tmp_dir: dir
  } do
    ask = %{"task_id" => "T1", "message" => "And?"}
    {now, job} = inside(dir, sessions: [opened("demo/T1", :working)])

    assert {:ok, "Sent to T1. It works, and gets it at its next step."} =
             Work.message(job, ask, now)

    assert_received {:act, sent}
    assert sent == send_session("demo/T1", "[Coordinator]\n\nAnd?")

    {now, job} = inside(dir, sessions: [%{opened("demo/T1", :idle) | undelivered: ["Stop"]}])

    assert {:ok, "Sent to T1. It never got these earlier messages" <> text} =
             Work.message(job, ask, now)

    assert text =~ ~s("Stop") and text =~ "Send again what still counts"
    flush()

    # opened again: nothing but its file is said
    {now, job} = inside(dir, acts: {:error, "It is open in another chi (process 7)."})
    assert {:error, text} = Work.message(job, ask, now)
    assert text == "T1 can't be opened again. It is open in another chi (process 7)."
    assert_received {:act, open}
    assert open == open_session("demo/T1", resume: "/s/demo/T1.jsonl")
    flush()

    File.rm_rf!(now.workers["T1"]["dir"])
    Process.put(:no_worktree, true)
    assert {:error, text} = Work.message(job, ask, now)
    assert text =~ "The worktree of T1" and text =~ "is gone, and git can't make it again"
    refute_received {:act, _}
  end

  test "a session is closed when chi says that it has ended, never before", %{tmp_dir: dir} do
    close = &Work.close(&1, %{"task_id" => "T1", "force" => &3}, &2)
    kept = fn -> refute_received({:git, ["-C", _, "worktree" | _]}) end

    {now, job} = inside(dir, sessions: [opened("demo/T1", :working)])
    assert {:error, "The worker is at work" <> _} = close.(job, now, false)
    {now, job} = inside(dir, sessions: [opened("demo/T1", :idle)], there: [client("t")])
    assert {:error, "The user is in it" <> _} = close.(job, now, false)
    {now, job} = inside(dir, sessions: [opened("demo/T1", :idle)])
    Process.put(:dirty, "?? a")
    assert {:error, "The worker has uncommitted" <> _} = close.(job, now, false)
    refute_received {:act, _}
    kept.()

    for {what, text} <- [
          waits?: "waits for an answer of the user",
          busy?: "Something of the worker's own"
        ] do
      {now, job} = inside(dir, sessions: [Map.put(opened("demo/T1", :idle), what, true)])
      assert {:error, said} = close.(job, now, false)
      assert said =~ text
    end

    # it is told to end, and does not
    assert {:error, "T1 has not ended yet" <> _} = close.(job, now, true)
    assert_received {:act, %{name: :stop_session, data: %{id: "demo/T1"}}}
    assert_received {:worker, _, %{"status" => "closing"}}
    kept.()

    # chi knows nothing of it, or another one has it, or nobody knows whether there is one
    for {acts, file} <- [
          {{:ok, nil}, "/s/x"},
          {{:error, "It is open in another chi."}, "/s/x"},
          {{:ok, nil}, nil}
        ] do
      {now, job} = inside(dir, acts: acts)
      now = put_in(now.workers["T1"]["file"], file)
      for force? <- [true, false], do: assert({:error, _} = close.(job, now, force?))
      kept.()
    end

    # there is nothing left that could be lost
    {now, job} = inside(dir, [])
    File.rm_rf!(now.workers["T1"]["dir"])
    assert {:ok, "Closed T1;" <> _} = close.(job, now, false)
  end

  test "an answer to the coordinator wakes it, one to the user does not; each is told once", %{
    tmp_dir: dir
  } do
    state = with_session(dir)
    entries = [answer("a1", "Done")]
    ctx = heard_by(entries)
    settled = &ChiOrchestrate.settled(%{session: opened("demo/T1", :idle), asked: &1}, &2, &3)

    assert {:noreply, next, [report]} = settled.(:opener, ctx, state)
    assert %{data: %{wake: true, details: %{"workers" => [told]}, text: text}} = report
    assert text == "Worker T1 (One):\n\nAfter the coordinator's message:\nDone"
    assert %{"task" => "T1", "cursor" => "a1", "status" => "idle"} = told
    assert next.workers["T1"]["status"] == "idle"
    # the same again
    assert {:noreply, ^next, []} = settled.(:opener, ctx, next)

    more =
      entries ++
        [
          %{id: "u", type: :user, text: "hi"},
          %{id: "a2", type: :assistant, stop_reason: :stop, text: "Hello"}
        ]

    assert {:noreply, _, [report]} = settled.(:user, heard_by(more), next)
    assert %{wake: false, text: text} = report.data
    assert text == ~s(Worker T1 (One\):\n\nAfter the user said "hi" in its session:\nHello)

    # nobody coordinates here, or it is not one of the workers
    off = %{state | mode: nil}
    assert settled.(:opener, ctx, off) == {:noreply, off}
    other = %{session: opened("demo/T7", :idle), asked: :opener}
    assert ChiOrchestrate.settled(other, ctx, state) == {:noreply, state}
  end

  test "it has failed, the user has stopped it, it has ended: said once, and woken for unless the user did it",
       %{
         tmp_dir: dir
       } do
    state = with_session(dir)
    ctx = heard_by([%{id: "a1", type: :assistant, stop_reason: :error, text: ""}])

    told = fn changes ->
      session = Map.merge(opened("demo/T1", :idle), changes)
      event = %{session: session, asked: :opener}

      {:noreply, next, [%{data: data}]} =
        ChiOrchestrate.settled(event, ctx, state)

      assert {:noreply, _, []} = ChiOrchestrate.settled(event, ctx, next)
      {next.workers["T1"]["status"], data.wake, data.text}
    end

    assert {"failed", true, text} = told.(%{error: "No key"})
    assert text =~ "It has failed: No key"
    assert {"stopped", false, text} = told.(%{error: "The user has stopped it.", stopped?: true})
    assert text =~ "The user has stopped it."
    assert {"idle", true, text} = told.(%{})
    assert text =~ "without an answer"

    ended = &ChiOrchestrate.ended(%{session: opened("demo/T1", :ended)}, ctx, &1)
    assert {:noreply, next, [%{data: %{wake: true}}]} = ended.(state)
    assert {:noreply, ^next} = ended.(next)
    closing = put_in(state.workers["T1"]["status"], "closing")
    assert ended.(closing) == {:noreply, closing}
  end

  test "while the coordinator works reports wait here, and are told together when it is done", %{
    tmp_dir: dir
  } do
    state = with_session(dir)
    ctx = heard_by([answer("a1", "Done")])
    busy = %{ctx | busy?: true}
    event = %{session: opened("demo/T1", :idle), asked: :opener}

    question = %{
      session_id: "demo/T1",
      question: %{kind: :confirm, title: "Run it?", text: "rm x"}
    }

    assert {:noreply, state, [again]} = ChiOrchestrate.asked(question, busy, state)
    assert again == timer(1000, :untold)
    assert {:noreply, state, [^again]} = ChiOrchestrate.settled(event, busy, state)
    assert {:noreply, ^state, [^again]} = ChiOrchestrate.handle_info(:untold, busy, state)

    # (a message goes there meanwhile: that it works again is what is kept)
    worker = state.workers["T1"]

    {:reply, :ok, state, [kept]} =
      ChiOrchestrate.handle_request({:worker, worker, %{"status" => "working"}}, busy, state)

    refute Map.has_key?(kept.data.data, "cursor")

    for {aborted?, wake?} <- [{false, true}, {true, false}] do
      assert {:noreply, next, [%{data: data}]} =
               ChiOrchestrate.at_rest(%{aborted?: aborted?}, ctx, state)

      assert data.text =~ ~r/has asked the user: Run it\? rm x\n.*Done$/s and data.wake == wake?
      assert [%{"cursor" => "a1", "status" => "working"}] = data.details["workers"]
      assert ChiOrchestrate.at_rest(%{aborted?: false}, ctx, next) == {:noreply, next, []}
      assert ChiOrchestrate.handle_info(:untold, ctx, next) == {:noreply, next, []}
    end

    assert ChiOrchestrate.terminate(:end, ctx, state) == []
  end

  test "opened again: only who was at work is looked at; who was cut off is told, and nobody is woken",
       %{
         tmp_dir: dir
       } do
    state = with_session(dir)
    worker = state.workers["T1"]

    {:reply, :ok, _, actions} =
      ChiOrchestrate.handle_request({:loaded, Map.take(state, [:mode, :workers])}, ctx(), state)

    [catch_up] = for %{name: :job, data: %{key: "again", fun: fun}} <- actions, do: fun

    play = fn state, options ->
      Test.job(
        fn
          {:call, :now} -> state
          {:call, said} -> tell(self(), said, :ok)
          {:act, action} -> tell(self(), {:act, action}, options[:acts])
        end,
        Keyword.take(options, [:sessions])
      )
    end

    assert catch_up.(play.(state, acts: {:error, "There is no session file."})) == []
    assert_received {:act, %{name: :open_session, data: %{resume: "/s/demo/T1.jsonl"} = data}}
    assert Map.keys(data) == [:id, :resume]
    assert_received {:lost, ^worker, reason}
    rests = put_in(state.workers["T1"]["status"], "idle")
    catch_up.(play.(rests, []))
    refute_received _
    # (after a crash of the extension its session is still there)
    catch_up.(play.(rests, sessions: [opened("demo/T1", :idle)]))
    assert_received {:heard, _, false}

    lost = {:lost, worker, reason}

    assert {:reply, :ok, next, [report]} =
             ChiOrchestrate.handle_request(lost, ctx(), state)

    assert next.workers["T1"]["status"] == "cut off" and report.data.wake == false
    assert report.data.text =~ "There is no session file."

    session = %{opened("demo/T1", :idle) | error: "chi ended while it was working."}

    for {cut_off?, wake?} <- [{true, false}, {false, true}] do
      ctx = heard_by([answer("a1", "Before")], [session])
      heard = {:heard, worker, cut_off?}

      assert {:reply, :ok, _, [%{data: data}]} =
               ChiOrchestrate.handle_request(heard, ctx, state)

      assert data.text =~ "Before" and data.wake == wake?
      assert data.text =~ "It was cut off when chi ended" == cut_off?
    end
  end

  test "/orchestrate show: a pane with chi attach, in Rex; else what to type; a tab is focused",
       %{
         tmp_dir: dir
       } do
    {now, job} = inside(dir, sessions: [opened("demo/T1", :idle)])
    place = now.workers["T1"]["dir"]
    assert {:ok, nil} = Work.show(job, "t1", now, "here")

    assert_received {:rex,
                     ["split", "-s", "here", "-b", "here", "--split=right", "-c", ^place | rest]}

    assert rest == ~w(--label T1 --json -- chi attach id-of-demo/T1)
    assert {:ok, text} = Work.show(job, "T1", now, nil)
    assert text =~ "chi attach id-of-demo/T1"
    assert {:error, "No recorded worker" <> _} = Work.show(job, "T9", now, nil)

    {now, job} = tools(dir)
    assert {:ok, nil} = Work.show(job, "T1", now, "here")
    assert_received {:rex, ["focus", "-s", "pane-1", "tab-1"]}
    closed = put_in(now.workers["T1"]["status"], "closed")
    assert {:error, "T1 has no tab now" <> _} = Work.show(job, "T1", closed, "here")

    state = coordinating(dir)
    assert {:reply, {:job, _}, ^state} = ChiOrchestrate.orchestrate("show T1", ctx(), state)

    for {args, state} <- [{"show", state}, {"show T1", %{state | mode: nil}}],
        do:
          assert(
            {:noreply, ^state, [%{name: :notify}]} =
              ChiOrchestrate.orchestrate(args, ctx(), state)
          )
  end

  # -- what must not be deleted, with the real Git ------------------------------------------------

  test "a new file is work, also when the user has told Git not to show such files", %{
    tmp_dir: dir
  } do
    {now, job, place} = real_git(dir, "[status]\n\tshowUntrackedFiles = no\n")
    File.write!(Path.join(place, "new.txt"), "work")

    assert {:error, "The worker has uncommitted" <> _} =
             Work.close(job, %{"task_id" => "T1"}, now)

    assert File.read!(Path.join(place, "new.txt")) == "work"

    # written after the look at it: Git itself refuses
    Process.put(:before_remove, fn -> File.write!(Path.join(place, "later.txt"), "work") end)
    File.rm!(Path.join(place, "new.txt"))

    assert {:ok, "T1 has ended, but its worktree was kept" <> _} =
             Work.close(job, %{"task_id" => "T1"}, now)

    assert File.read!(Path.join(place, "later.txt")) == "work"

    Process.delete(:before_remove)
    assert {:ok, "Closed T1;" <> _} = Work.close(job, %{"task_id" => "T1", "force" => true}, now)
    refute File.dir?(place)
  end

  test "commits that are on no branch would be gone with the worktree", %{tmp_dir: dir} do
    {now, job, place} = real_git(dir, "")
    commit = ["commit", "--allow-empty", "-qm", "on no branch"]
    git!(dir, ["-C", place, "checkout", "-q", "--detach"])
    git!(dir, ["-C", place | commit])

    assert {:error, "The worker has commits that are on no branch" <> _} =
             Work.close(job, %{"task_id" => "T1"}, now)

    assert File.dir?(place)
    git!(dir, ["-C", place, "branch", "kept"])
    assert {:ok, "Closed T1;" <> _} = Work.close(job, %{"task_id" => "T1"}, now)
  end

  # A repository with the worktree of T1, whose tab is closed, and a configuration of Git that is the test's.
  defp real_git(dir, config) do
    {now, job} = tools(dir)

    File.write!(
      Path.join(dir, "gitconfig"),
      "[user]\n\tname = F\n\temail = f@example.invalid\n" <> config
    )

    repo = Path.join(now.mode["home"], "repo")
    place = now.workers["T1"]["dir"]
    git!(dir, ["init", "-q", repo])
    git!(dir, ["-C", repo, "commit", "--allow-empty", "-qm", "initial"])
    git!(dir, ["-C", repo, "worktree", "add", "-q", "-b", "demo/t1", place])
    close("pane-1")
    Process.put(:tabs, %{"main" => "tab-9"})

    play = fn
      {:exec, "git", args, _} ->
        if "remove" in args, do: Process.get(:before_remove, fn -> :ok end).()
        {out, code} = git(dir, args, :real)
        {:ok, %{code: code, stdout: out, stderr: out}}

      other ->
        job.private.play.(other)
    end

    Process.put(:job, Test.job(play, cwd: dir))
    {put_in(now.workers["T1"]["repo"], repo), Process.get(:job), place}
  end

  defp git!(dir, args), do: {_, 0} = git(dir, args, :real)

  defp git(dir, args, :real) do
    own = [{"GIT_CONFIG_GLOBAL", Path.join(dir, "gitconfig")}, {"GIT_CONFIG_NOSYSTEM", "1"}]
    System.cmd("git", args, env: own, stderr_to_stdout: true)
  end

  # -- a new session goes on with the workers of an old one ------------------------------------------

  test "the list beside the tracker has the workers of the session; what it was told is in its file",
       %{
         tmp_dir: dir
       } do
    {state, _job} = listing(dir, ["T1", "T2"])

    assert %{"T1" => %{"status" => "working", "by" => %{"id" => "old", "file" => file}}} =
             list(state)

    change = {:worker, state.workers["T1"], %{"status" => "failed", "cursor" => "x"}}
    {:reply, :ok, state, [kept]} = ChiOrchestrate.handle_request(change, ctx(), state)

    assert %{"T1" => %{"status" => "failed"} = row, "T2" => %{"status" => "working"}} =
             list(state)

    refute Map.has_key?(row, "cursor")

    assert File.ls!(Path.dirname(Core.list_path(state.mode))) |> Enum.sort() == [
             "notes",
             "workers.json"
           ]

    event = %{session: opened("demo/T1", :idle), asked: :opener}

    {:noreply, state, [report]} =
      ChiOrchestrate.settled(event, heard_by([answer("a1", "Done")]), state)

    there = fn -> Work.theirs(state.mode, with_root(dir, []), %{}, "new")["T1"] end

    # (the extension has crashed, or the session is opened again: what it was told is in no file yet)
    told = %{
      type: :custom_message,
      custom_type: report.data.custom_type,
      details: report.data.details
    }

    branch = [entry("worker", kept.data.data), told]
    again = with_root(dir, branch: branch, session: %{id: "old", file: file})
    found = %{mode: state.mode, workers: Map.take(state.workers, ["T1"])}
    {:reply, :ok, _, _} = ChiOrchestrate.handle_request({:loaded, found}, again, state)
    refute Map.has_key?(list(state)["T1"], "cursor")
    # (no file: nobody has read it)
    assert %{"status" => "failed"} = row = there.()
    refute Map.has_key?(row, "cursor")

    lines = [
      %{type: "session", id: "old"},
      %{type: "custom", customType: kept.data.custom_type, data: kept.data.data},
      %{
        type: "message",
        id: "1",
        message: %{role: "user", content: ~s(about "chi-orchestrate-report")}
      },
      %{
        type: "custom_message",
        customType: report.data.custom_type,
        content: "x",
        details: report.data.details
      }
    ]

    File.write!(file, Enum.map_join(lines, "\n", &JSON.encode!/1) <> "\n{\"chi-orchestrate-")
    assert %{"cursor" => "a1", "status" => "idle"} = there.()

    planted = %{
      "task" => "T1",
      "orchestration" => state.workers["T1"]["orchestration"],
      "status" => "\e[2J"
    }

    File.write!(
      file,
      JSON.encode!(%{type: "custom", customType: kept.data.custom_type, data: planted})
    )

    assert %{"status" => "failed"} = there.()
    File.rm!(file)
    File.mkdir!(file)
    assert %{"status" => "failed"} = there.()
  end

  test "of a list nothing is believed that could lead elsewhere", %{tmp_dir: dir} do
    {state, _job} = listing(dir, ["T1"])
    path = Core.list_path(state.mode)
    whole = path |> File.read!() |> JSON.decode!()
    here = ctx(env: %{"CHI_ORCHESTRATE_ROOT" => Path.join(dir, "workers")})
    read = fn -> Work.read_list(state.mode, here) end
    assert %{"T1" => row} = read.()
    assert row["orchestration"] == [state.mode["home"], "demo"]

    for {key, value} <- [
          {"dir", "/Users/x/work"},
          {"dir", row["dir"] <> "/.."},
          {"session", "another"},
          {"branch", "main"},
          {"task", "T1/../../x"},
          {"title", ["x"]},
          {"kind", "elsewhere"},
          {"status", "rm"},
          {"repo", "--upload-pack=x"},
          {"file", "s.jsonl"},
          {"window", "-C"},
          {"pane", "a b"},
          {"model", "--extension=/x.ex"},
          {"cursor", %{}},
          {"base", "-b"},
          {"by", nil},
          {"by", %{"id" => "--x", "pid" => "1"}},
          {"by", %{"id" => "x", "pid" => "1", "file" => "x"}}
        ] do
      File.write!(path, JSON.encode!(put_in(whole, ["workers", Access.at(0), key], value)))
      assert read.() == %{}, "#{key}: #{inspect(value)}"
    end

    for text <- [
          "",
          "[]",
          "{",
          ~s({"version":2,"workers":[]}),
          ~s({"version":1,"workers":{}}),
          ~s({"version":1,"workers":[1,null]})
        ] do
      File.write!(path, text)
      assert read.() == %{}
    end

    File.write!(path, JSON.encode!(whole) <> String.duplicate(" ", 1024 * 1024))
    assert read.() == %{}
    File.write!(path <> "x", JSON.encode!(whole))
    File.rm!(path)
    File.ln_s!(path <> "x", path)
    assert read.() == %{}
  end

  test "what is another one's now: as the list says it, and who it is", %{tmp_dir: dir} do
    {state, _job} = listing(dir, ["T1", "T2"])
    listed = list(state)
    saved = state.rows
    new = %{"id" => "new", "pid" => "1", "name" => "The\nnew one"}
    assert Core.split(saved, listed, "old") == {saved, %{}}
    assert Core.split(saved, %{}, "old") == {saved, %{}}
    taken = put_in(listed["T2"]["by"], new)
    assert {%{"T1" => _} = mine, %{"T2" => _} = others} = Core.split(saved, taken, "old")
    assert map_size(mine) == 1 and map_size(others) == 1
    # (a fork of the old one has its entries, too)
    assert Core.split(saved, listed, "fork") == {%{}, listed}

    assert Core.belongs_to(others, "demo") =~
             ~s(T2 belongs to the session "The new one" \(chi --session new\) now. /orchestrate demo)

    # the old one is opened again
    File.write!(
      Core.list_path(state.mode),
      JSON.encode!(%{version: 1, workers: Map.values(taken)})
    )

    branch = [entry("mode", state.mode) | for({_, row} <- saved, do: entry("worker", row))]
    here = with_root(dir, branch: branch, session: %{id: "old", file: "/s/old.jsonl"})
    found = %{mode: Map.put(state.mode, "lock", "x"), workers: saved}
    {:ok, new_state, _} = ChiOrchestrate.init(ctx())

    {:reply, :ok, again, actions} =
      ChiOrchestrate.handle_request({:loaded, found}, here, %{new_state | said: [{"t", nil}]})

    assert Map.keys(again.workers) == ["T1"] and Map.keys(again.others) == ["T2"]
    assert %{name: :notify, data: %{text: "T2 belongs to" <> _}} = List.last(actions)
    assert list(again)["T2"]["by"]["id"] == "new"
    assert File.read!(Core.tracker(state.mode)) =~ "working (session), of another session |"
    {:error, text} = Work.message(nil, %{"task_id" => "t2"}, again)
    assert text =~ "The worker of T2 belongs to the session" and text =~ "/orchestrate demo"
  end

  test "taken over: asked once, the first before the lock, and each as the old one had it", %{
    tmp_dir: dir
  } do
    {state, _} = listing(dir, ["T1", "T2", "T10"])
    said = take_over(dir, state, true)

    assert [
             {:confirm, ~s(Take over 3 workers of the session "Old" \(chi --session old\)?),
              text},
             {:open, "demo/T1", nil},
             {:lock, _},
             {:open, "demo/T2", "new"},
             {:open, "demo/T10", "new"}
           ] = said.did

    assert text =~ "T1 Do T1: working\nT2 Do T2: working\nT10 Do T10: working\n"

    assert Map.keys(said.state.workers) |> Enum.sort() == ~w(T1 T10 T2) and
             said.state.others == %{}

    for {_, row} <- list(said.state), do: assert(row["by"]["id"] == "new")
    # the cursor is kept in this session, as no report of its own has it
    assert [%{"cursor" => nil, "task" => "T1"} | _] =
             for(
               %{name: :append_entry, data: %{custom_type: "chi-orchestrate-worker", data: row}} <-
                 said.actions,
               do: row
             )

    assert [first | reports] =
             for(%{name: :send_message, data: %{text: text}} <- said.actions, do: text)

    assert first =~ "until now the session \"Old\"" and
             first =~
               ~s(- T2 \(Do T2\): working. It never got these earlier messages of its coordinator: "Stop")

    assert first =~ "- T10 (Do T10): working. It waits for an answer of the user"
    assert reports == []
  end

  test "the first one can't be had: as it says, and nothing else is tried", %{tmp_dir: dir} do
    {state, _} = listing(dir, ["T1", "T2"])

    why =
      "The agent belongs to another session. That session is open in this chi, and it is working."

    said = take_over(dir, state, true, fn _id -> {:error, why} end)
    assert [{:confirm, _, _}, {:open, "demo/T1", nil}] = said.did
    assert said.result == {:error, why <> " Nothing was changed."}
    for {_, row} <- list(state), do: assert(row["by"]["id"] == "old")
  end

  test "one of the others can't be had: the rest goes over, that one stays listed", %{
    tmp_dir: dir
  } do
    {state, _} = listing(dir, ["T1", "T2", "T3"])

    said =
      take_over(
        dir,
        state,
        true,
        &if(&1 == "demo/T2", do: {:error, "Its model is gone."}, else: {:ok, nil})
      )

    assert said.result == :ok
    assert Map.keys(said.state.workers) == ["T1", "T3"] and Map.keys(said.state.others) == ["T2"]

    assert %{"T1" => "new", "T2" => "old", "T3" => "new"} =
             Map.new(list(said.state), fn {task, row} -> {task, row["by"]["id"]} end)

    assert Enum.any?(
             said.actions,
             &(&1.name == :send_message and
                 &1.data.text =~ "T2 was not taken over: Its model is gone.")
           )
  end

  test "no: this session coordinates without them", %{tmp_dir: dir} do
    {state, _} = listing(dir, ["T1"])
    said = take_over(dir, state, false)
    assert [{:confirm, _, _}, {:lock, _}] = said.did
    assert said.state.workers == %{} and Map.keys(said.state.others) == ["T1"]
    assert list(said.state)["T1"]["by"]["id"] == "old"
  end

  test "workers in tabs go along by the list alone; what has no worktree, or is closed, is not asked for",
       %{
         tmp_dir: dir
       } do
    {state, _} = listing(dir, ["T1", "T2", "T3"])

    tab = %{
      "kind" => "tab",
      "window" => "window:1",
      "pane" => "block:1",
      "status" => "idle",
      "file" => nil
    }

    {:reply, _, state, _} =
      ChiOrchestrate.handle_request({:worker, state.workers["T1"], tab}, ctx(), state)

    {:reply, _, state, _} =
      ChiOrchestrate.handle_request(
        {:worker, state.workers["T2"], %{"status" => "closed"}},
        ctx(),
        state
      )

    File.rm_rf!(state.workers["T3"]["dir"])
    said = take_over(dir, state, true)
    assert [{:confirm, "Take over 1 worker of" <> _, text}, {:lock, _}] = said.did

    assert text =~ "T1 Do T1: idle, in a tab" and
             text =~ "T3 stays where it is: its worktree is gone."

    assert %{"T1" => %{"pane" => "block:1", "window" => "window:1"}} = said.state.workers
    assert {:error, text} = Work.message(nil, %{"task_id" => "T2"}, said.state)
    assert text =~ "It is closed; its branch is there."
  end

  test "workers in tabs alone: who coordinates them does not make way, so nobody is asked", %{
    tmp_dir: dir
  } do
    {state, _} = listing(dir, ["T1"])
    tab = %{"kind" => "tab", "window" => "window:1", "pane" => "block:1", "file" => nil}

    {:reply, _, state, _} =
      ChiOrchestrate.handle_request({:worker, state.workers["T1"], tab}, ctx(), state)

    lock = Core.tracker(state.mode) <> ".lock"
    File.write!(lock, "#{System.pid()}:old")
    said = take_over(dir, state, true)

    assert {[], {:error, "demo is already coordinated elsewhere, by session old" <> _}} =
             {said.did, said.result}

    assert File.read!(lock) == "#{System.pid()}:old"
  end

  test "a chi that is too old, or not in the background: sessions stay, with the reason", %{
    tmp_dir: dir
  } do
    {state, _} = listing(dir, ["T1"])
    said = take_over(dir, state, true, fn _ -> flunk("opened") end, nil)
    assert [{:notify, text}, {:lock, _}] = said.did
    assert text =~ "T1 stays where it is: This chi is too old"
    Lock.release(said.state.mode)
    said = take_over(dir, state, true, fn _ -> flunk("opened") end, false)

    assert [
             {:notify, "T1 stays where it is: This chi doesn't run in the background" <> _},
             {:lock, _}
           ] = said.did
  end

  # Git lists other worktrees: that of T1 would be removed in a repository that only the list names.
  test "a worktree of another repository than the list says is not taken", %{tmp_dir: dir} do
    {state, _} = listing(dir, ["T1"])
    Process.put(:worktrees, "worktree /other\n")
    said = take_over(dir, state, true)
    assert [{:notify, text}, {:lock, _}] = said.did
    assert text =~ "its worktree is not one of"
  end

  # An old session, with workers in sessions that work.
  defp listing(dir, tasks) do
    Process.delete(:worktrees)
    mode = mode(dir)
    File.mkdir_p!(Path.join(dir, "workers"))
    root = Work.root(ctx(env: %{"CHI_ORCHESTRATE_ROOT" => Path.join(dir, "workers")}))

    workers =
      for task <- tasks, into: %{} do
        place = Core.worktree(root, mode["home"], "demo", task)
        File.mkdir_p!(place)
        file = Path.join(dir, task <> ".jsonl")
        File.write!(file, "")

        {task,
         %{
           "task" => task,
           "kind" => "session",
           "title" => "Do " <> task,
           "repo" => mode["home"],
           "dir" => place
         }
         |> Map.merge(%{
           "branch" => Core.branch("demo", task, "Do " <> task),
           "base" => "HEAD",
           "model" => "p/m:high"
         })
         |> Map.merge(%{
           "session" => Core.session_id(place),
           "status" => "working",
           "file" => file
         })
         |> Map.put("orchestration", [mode["home"], "demo"])}
      end

    branch = [entry("mode", mode) | for({_, worker} <- workers, do: entry("worker", worker))]

    here =
      with_root(dir,
        branch: branch,
        session: %{id: "old", file: Path.join(dir, "old.jsonl"), name: "Old"}
      )

    {:ok, state, _} = ChiOrchestrate.init(ctx())

    {:reply, :ok, state, _} =
      ChiOrchestrate.handle_request({:loaded, %{mode: mode, workers: workers}}, here, %{
        state
        | said: [{"t", nil}]
      })

    {state, here}
  end

  defp with_root(dir, options),
    do: ctx([env: %{"CHI_ORCHESTRATE_ROOT" => Path.join(dir, "workers")}] ++ options)

  defp list(state),
    do:
      state.mode
      |> Core.list_path()
      |> File.read!()
      |> JSON.decode!()
      |> Map.fetch!("workers")
      |> Map.new(&{&1["task"], &1})

  # `/orchestrate demo` in a session that is new: what was done, in its order, and what it has then.
  defp take_over(dir, old, answer, opens \\ fn _id -> {:ok, nil} end, background? \\ true) do
    {:ok, state, _} = ChiOrchestrate.init(ctx())
    lock = Core.tracker(old.mode) <> ".lock"
    Process.put(:held, {state, []})
    Process.put(:did, [])
    did = &Process.put(:did, [&1 | Process.get(:did)])

    there =
      for task <- Map.keys(old.workers),
          do: %{
            opened("demo/" <> task, :working)
            | undelivered: if(task == "T2", do: ["Stop"], else: []),
              waits?: task == "T10"
          }

    here =
      with_root(dir,
        session: %{id: "new", file: "/s/new.jsonl", name: "New"},
        sessions: there,
        opened: Map.new(there, &{&1.id, Test.ctx(entries: [])})
      )

    play = fn
      {:confirm, title, text} ->
        did.({:confirm, title, text}) && answer

      {:call, request} ->
        if match?({:open, _}, request), do: did.({:lock, File.read!(lock)})
        {state, actions} = Process.get(:held)

        case ChiOrchestrate.handle_request(request, here, state) do
          {:reply, answer, state} ->
            tap(answer, fn _ -> Process.put(:held, {state, actions}) end)

          {:reply, answer, state, more} ->
            tap(answer, fn _ -> Process.put(:held, {state, actions ++ more}) end)
        end

      {:act, %{name: :job, data: %{fun: fun}}} ->
        fun.(Process.get(:job)) && {:ok, nil}

      {:act, %{name: :notify, data: %{text: text}}} ->
        did.({:notify, text}) && {:ok, nil}

      {:act, %{name: :open_session, data: %{take_over: true, resume: _} = data}} ->
        by = if File.exists?(lock), do: lock |> File.read!() |> String.split(":") |> List.last()
        did.({:open, data.id, by})
        opens.(data.id)

      {:exec, "ps", args, _} ->
        system("ps", args)

      {:exec, "git", ["-c", _ | args], _} ->
        if "list" in args,
          do: said(Process.get(:worktrees, "worktree #{old.mode["home"]}\nHEAD c0\n")),
          else: said(old.mode["home"] <> "\n")
    end

    job =
      Test.job(play,
        cwd: dir,
        env: %{"CHI_ORCHESTRATE_ROOT" => Path.join(dir, "workers")},
        session: %{id: "new", file: "/s/new.jsonl"},
        sessions: there
      )

    job =
      put_in(
        job.private.ctx,
        if(background? == nil,
          do: Map.delete(job.private.ctx, :background?),
          else: %{job.private.ctx | background?: background?}
        )
      )

    Process.put(:job, job)
    result = ChiOrchestrate.open(job, nil, "demo")
    {state, actions} = Process.get(:held)
    %{did: Enum.reverse(Process.get(:did)), state: state, actions: actions, result: result}
  end

  # -- whose an answer is -------------------------------------------------------------------------

  test "a tab: an answer after one of its programs woke it is told, and wakes the coordinator", %{
    tmp_dir: dir
  } do
    task = [asks("[Coordinator]\n\nBuild it"), starts("process", "p1"), says("It builds, I wait")]
    {state, told} = tab_hears(coordinating(dir), task)
    assert [{true, text}] = told
    assert text =~ "It builds, I wait"
    # much later, and the user has said something in between
    talk = task ++ [asks("how is it?"), says("Not yet")]
    assert {state, [{false, _}]} = tab_hears(state, talk)
    done = talk ++ [wakes("process", "p1"), calls("bash"), says("All is green")]
    assert {state, [{true, text}]} = tab_hears(state, done)
    assert text =~ "It went on by itself:\nAll is green"
    assert {_, []} = tab_hears(state, done)
  end

  test "a tab: the user types while it works on the coordinator's message: that is still answered",
       %{
         tmp_dir: dir
       } do
    both = [asks("[Coordinator]\n\nFix it"), calls("bash"), asks("in lib, please"), says("Fixed")]
    assert {state, [{true, text}]} = tab_hears(coordinating(dir), both)
    assert text =~ "After the coordinator's message:\nFixed"

    # and what they begin by themselves stays quiet, also when their own program wakes it, whatever was started for the coordinator
    more = [asks("[Coordinator]\n\nMore"), starts("process", "p1"), says("Started")]
    assert {state, [{true, _}]} = tab_hears(state, both ++ more)
    theirs = both ++ more ++ [asks("run the server"), starts("process", "p2"), says("It runs")]
    assert {state, [{false, _}]} = tab_hears(state, theirs)
    ended = theirs ++ [wakes("process", "p2"), says("It ended")]
    assert {state, [{false, text}]} = tab_hears(state, ended)
    assert {_, [{true, _}]} = tab_hears(state, ended ++ [wakes("process", "p1"), says("Built")])
    assert text =~ "It ended"
  end

  test "a tab: a request that failed is no answer; repeated by itself, the answer is told", %{
    tmp_dir: dir
  } do
    state = put_in(coordinating(dir).workers["T1"]["status"], "working")
    failed = [asks("[Coordinator]\n\nFix it"), broke("error", "overloaded")]
    assert {state, []} = tab_hears(state, failed)
    assert {state, [{true, text}]} = tab_hears(state, failed ++ [says("Fixed")])
    assert text =~ "Fixed" and not (text =~ "overloaded")

    # it stays so: told when it doesn't work any more, though its file is the same
    again = failed ++ [says("Fixed"), asks("[Coordinator]\n\nMore"), broke("error", "No key")]
    assert {state, []} = tab_hears(state, again)
    state = put_in(state.workers["T1"]["status"], "idle")
    assert {state, [{true, text}]} = tab_hears(state, again)
    assert text =~ "No key"
    # the user has it try again: the coordinator's message is still open
    again = again ++ [asks("go on"), says("More is done")]
    assert {state, [{true, _}]} = tab_hears(state, again)
    # they stop it
    stopped = again ++ [asks("[Coordinator]\n\nLast"), broke("aborted", nil)]
    assert {_, [{false, text}]} = tab_hears(state, stopped)
    assert text =~ "stopped"
  end

  test "a tab: what was said on a branch that the user has left is told once", %{tmp_dir: dir} do
    first = [asks("[Coordinator]\n\nDo it"), says("Done")]
    {state, [_]} = tab_hears(coordinating(dir), first)
    # (`/tree`: both answers of the first branch are behind it)
    left =
      first ++ [Map.put(asks("[Coordinator]\n\nOther"), "parentId", nil), says("Other is done")]

    assert {_, [{true, text}]} = tab_hears(state, left)
    assert text =~ "Other is done" and not (text =~ "\nDone")
  end

  test "in any order, looked at in any moment, whatever is lost: each answer once, and whoever waits for it is woken",
       %{tmp_dir: dir} do
    for seed <- 1..150 do
      :rand.seed(:exsss, {seed, 2, 3})
      {entries, answers} = talk(Enum.random(5..25))

      whole = [
        %{
          type: :custom,
          custom_type: "chi-orchestrate-worker",
          data: Map.put(coordinating(dir).workers["T1"], "status", "idle")
        }
      ]

      start = put_in(coordinating(dir).workers["T1"]["status"], "idle")

      {_state, _kept, told} =
        Enum.reduce(looks(entries), {start, whole, []}, fn seen, {state, kept, told} ->
          {state, new, now} = tab_hears(state, seen, :entries)
          kept = kept ++ new
          # (the extension crashes, or chi: only what is in the session is known then)
          state =
            if :rand.uniform(3) == 1,
              do: %{state | seen: %{}, untold: [], workers: Core.saved_workers(kept, state.mode)},
              else: state

          {state, kept, told ++ now}
        end)

      for {word, ours?} <- answers do
        assert [{wake?, _}] = Enum.filter(told, fn {_, text} -> text =~ ~r/^#{word}$/m end),
               "seed #{seed}: #{word} in #{inspect(told)}"

        assert wake? or not ours?, "seed #{seed}: nobody is woken for #{word}"
      end

      words = &for({word, ours?} <- answers, &1 =~ ~r/^#{word}$/m, do: ours?)

      for {true, text} <- told,
          do: assert(true in words.(text), "seed #{seed}: woken for #{text}")
    end
  end

  # A conversation of a worker, and for each answer whether the coordinator waits for it: it is among those for whom the run was, or for whom the program was started that began it.
  defp talk(steps) do
    {entries, answers, _programs} =
      Enum.reduce(1..steps, {[], [], []}, fn n, {entries, answers, programs} ->
        {cause, began} =
          case Enum.random([:ours, :theirs, :program]) do
            :program when programs != [] ->
              {id, whose} = Enum.random(programs)
              {whose, wakes("process", id)}

            :theirs ->
              {:theirs, asks("x")}

            _ours ->
              {:ours, asks("[Coordinator]\n\nx")}
          end

        {joined, joins} =
          Enum.random([
            {[], nil},
            {[], nil},
            {[calls("bash"), asks("[Coordinator]\n\ny")], :ours},
            {[calls("bash"), asks("y")], :theirs}
          ])

        whose = if :ours in [cause, joins], do: :ours, else: :theirs
        started = if :rand.uniform(3) == 1, do: [{"p#{n}", whose}], else: []
        failed = if :rand.uniform(4) == 1, do: [broke("error", "overloaded")], else: []
        starts = for {id, _whose} <- started, do: starts("process", id)
        run = [began] ++ joined ++ failed ++ starts ++ [says("w#{n}")]
        {entries ++ run, [{"w#{n}", whose == :ours} | answers], started ++ programs}
      end)

    {entries, answers}
  end

  # (always at rest: a look never falls between a failure and its repetition, which another test is about)
  defp looks(entries) do
    ends =
      for n <- 1..length(entries),
          Enum.at(entries, n)["message"]["stopReason"] == nil,
          :rand.uniform(4) == 1,
          do: Enum.take(entries, n)

    Enum.reject(ends, &(List.last(&1)["message"]["stopReason"] == "error")) ++ [entries, entries]
  end

  test "a session: the same rule, also when chi says that the user has asked last", %{
    tmp_dir: dir
  } do
    said = &%{id: &1, type: :user, text: &2}

    ran = &%{id: &1, type: :tool_result, tool_name: &2, text: "Started #{&3}."}
    news = &%{id: &1, type: :custom_message, custom_type: &2, text: "#{&3} (x) ended"}

    settled =
      &ChiOrchestrate.settled(%{session: opened("demo/T1", :idle), asked: &1}, heard_by(&2), &3)

    entries = [
      ran.("t0", "run_in_pane", "run-1"),
      answer("a1", "I wait"),
      said.("u1", "hi"),
      answer("a2", "hello")
    ]

    {:noreply, state, [_]} = settled.(:user, entries, with_session(dir))
    later = entries ++ [news.("n1", "chi-rex-run", "run-1"), answer("a3", "Green")]

    assert {:noreply, state, [%{data: %{wake: true}}]} =
             settled.(:user, later, state)

    theirs =
      later ++
        [
          said.("u2", "serve"),
          ran.("t1", "process", "p1"),
          answer("a5", "It runs"),
          news.("n2", "process", "p1"),
          answer("a6", "It ended")
        ]

    assert {:noreply, _, [%{data: %{wake: false, text: text}}]} =
             settled.(:user, theirs, state)

    assert text =~ "It ended"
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
    do:
      options_ctx(
        Keyword.merge([client: client("t"), clients: [client("t"), client("t2")]], options)
      )

  # (`client: nil`: nobody has asked)
  defp options_ctx(options),
    do: options |> Enum.reject(&(&1 == {:client, nil})) |> Test.ctx()

  defp client(id), do: %{id: id, kind: "tui", name: nil, part?: true}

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
    # (`pane` is what `:now` adds for a tool)
    state = %{state | mode: mode, workers: %{"T1" => worker}}
    Map.merge(state, %{said: [{"t", "main"}], loaded?: true, pane: "main"})
  end

  # What a worker in a tab has written, each entry behind the one before unless it says otherwise.
  defp asks(text), do: %{"message" => %{"role" => "user", "content" => text}}
  defp says(text), do: assistant("stop", [%{type: "text", text: text}])

  defp starts(tool, id),
    do: %{
      "message" => %{"role" => "toolResult", "toolName" => tool, "content" => "Started #{id}. …"}
    }

  defp calls(tool),
    do: assistant("toolUse", [%{type: "toolCall", id: "c", name: tool, arguments: %{}}])

  defp broke(reason, error), do: put_in(assistant(reason, [])["message"]["errorMessage"], error)

  defp wakes(type, id),
    do: %{
      "type" => "custom_message",
      "customType" => type,
      "content" => "#{id} (x) ended after 2 s."
    }

  defp assistant(reason, content),
    do: %{"message" => %{"role" => "assistant", "stopReason" => reason, "content" => content}}

  # The coordinator looks at the file of T1: its state, and `{woken?, text}` of what it was told; `:entries`: also what its session keeps of that.
  defp tab_hears(state, entries, how \\ :told) do
    lines =
      for {entry, n} <- Enum.with_index(entries, 1),
          do:
            Map.merge(
              %{"type" => "message", "id" => "e#{n}", "parentId" => if(n > 1, do: "e#{n - 1}")},
              entry
            )

    dir = state.workers["T1"]["dir"] <> ".sessions"
    File.mkdir_p!(dir)
    file = Path.join(dir, "x_s1.jsonl")
    # (another revision each time that there is more)
    text = Enum.map_join(lines, "\n", &JSON.encode!/1)
    if File.read(file) != {:ok, text}, do: File.write!(file, text)
    {:noreply, _, [look | _]} = ChiOrchestrate.handle_info(:look, ctx(), state)
    [look] = Test.jobs([look])
    Process.put(:held, {state, []})

    look.(
      Test.job(fn {:call, request} ->
        {state, actions} = Process.get(:held)

        case ChiOrchestrate.handle_request(request, ctx(), state) do
          {:reply, answer, state} ->
            tap(answer, fn _ -> Process.put(:held, {state, actions}) end)

          {:reply, answer, state, more} ->
            tap(answer, fn _ -> Process.put(:held, {state, actions ++ more}) end)
        end
      end)
    )

    {state, actions} = Process.get(:held)
    told = for %{name: :send_message, data: data} <- actions, do: {data[:wake] == true, data.text}

    kept =
      Enum.flat_map(actions, fn
        %{name: :append_entry, data: data} ->
          [Map.put(data, :type, :custom)]

        %{name: :send_message, data: data} ->
          [%{type: :custom_message, custom_type: data.custom_type, details: data[:details]}]

        _ ->
          []
      end)

    if how == :entries, do: {state, kept, told}, else: {state, told}
  end

  # The same with its worker in a session.
  defp with_session(dir) do
    changes = %{"kind" => "session", "file" => "/s/demo/T1.jsonl", "status" => "working"}

    update_in(
      coordinating(dir).workers["T1"],
      &(&1 |> Map.drop(["window", "pane"]) |> Map.merge(changes))
    )
  end

  defp opened(id, status) do
    %{id: id, status: status, text: nil, error: nil, stopped?: false, undelivered: []}
    |> Map.merge(%{
      waits?: false,
      busy?: false,
      file: "/s/#{id}.jsonl",
      session_id: "id-of-" <> id
    })
  end

  defp answer(id, text), do: %{id: id, type: :assistant, stop_reason: :stop, text: text}

  defp heard_by(entries, sessions \\ [opened("demo/T1", :idle)]) do
    first = %{id: "u0", type: :user, text: "[Coordinator]\n\nDo it"}
    ctx(sessions: sessions, opened: %{"demo/T1" => Test.ctx(entries: [first | entries])})
  end

  defp flush,
    do:
      (receive do
         _ -> flush()
       after
         0 -> :ok
       end)

  # What a tool gets in a chi that runs in the background, whose workers are sessions.
  defp inside(dir, options) do
    {options, more} = Keyword.split(options, [:background?, :there, :acts])
    {now, job} = tools(dir)
    now = %{now | workers: with_session(dir).workers}
    File.mkdir_p!(now.workers["T1"]["dir"])
    Process.delete(:dirty)
    me = self()
    Process.put(:acts, options[:acts] || {:ok, nil})

    play = fn
      {:act, %{name: :job} = action} -> job.private.play.({:act, action})
      {:act, action} -> tell(me, {:act, action}, Process.get(:acts))
      {:sleep, _ms} -> :ok
      {:call, {:heard, _, _}} -> :ok
      other -> job.private.play.(other)
    end

    opened =
      for %{id: id} <- more[:sessions] || [],
          into: %{},
          do: {id, Test.ctx(clients: options[:there] || [])}

    background? = Keyword.get(options, :background?, true)

    options =
      Keyword.merge(
        [
          cwd: dir,
          agent_dir: Path.join(dir, "agent"),
          settings: %{workers: :session},
          opened: opened,
          session: %{id: "co", file: "/s/co.jsonl"},
          env: %{"CHI_ORCHESTRATE_ROOT" => Path.join(dir, "workers")},
          model: %{provider: "p", id: "m"},
          thinking_level: :high
        ],
        more
      )

    job = put_in(Test.job(play, options).private.ctx.background?, background?)
    Process.put(:job, job)
    {now, Process.get(:job)}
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
      |> String.replace("## Tasks", "## Tasks\n\n- T1: One\n- T2: Two\n- T3: Three")
      |> String.replace("## Worker rules", "## Worker rules\n\nAlways test.")

    File.write!(path, doc)
    me = self()

    play = fn
      {:call, {:worker, _, _} = said} ->
        tell(me, said, :ok)

      {:on_abort, _fun} = said ->
        tell(me, said, :ok)

      # (nobody waits for this job: here it runs at once)
      {:act, %{name: :job, data: %{fun: fun}}} ->
        tell(me, fun.(Process.get(:job)), {:ok, nil})

      {:exec, "git", ["-c", "status.showUntrackedFiles=all" | args], _} ->
        tell(me, {:git, args}, git(args, state.mode["home"]))

      {:exec, "rex", args, _} ->
        tell(me, {:rex, args}, rex(args))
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
      "--show-toplevel" in args ->
        said(home <> "\n")

      "symbolic-ref" in args ->
        {:ok, %{code: 1, stdout: "", stderr: ""}}

      "status" in args ->
        said(Process.get(:dirty, ""))

      "rev-parse" in args ->
        said("c0\n")

      "for-each-ref" in args ->
        said("c0 commit refs/heads/x\n")

      "add" in args and Process.get(:no_worktree) ->
        failed(128, "fatal: missing but already registered")

      true ->
        said("")
    end
  end

  # Rex finds a tab by any pane that is open.
  defp rex(args) do
    pane = Enum.at(args, Enum.find_index(args, &(&1 == "-s")) + 1)

    cond do
      failure = Process.get(:failures, %{})[pane] ->
        failure

      pane in Process.get(:closed, []) ->
        not_found(args, pane)

      List.first(args) == "block" and Enum.at(args, 5) in Process.get(:closed, []) ->
        not_found(args, Enum.at(args, 5))

      true ->
        answer(args)
    end
  end

  # (the words and exit codes of the real one)
  defp not_found(["block" | _], pane),
    do:
      failed(
        3,
        ~s(Error: block target "#{pane}" not found: session scope: no open block has ID "#{pane}")
      )

  defp not_found(_args, pane),
    do: failed(3, ~s(Error: session target "#{pane}" not found: no open block has ID "#{pane}"))

  defp failed(code, text), do: {:ok, %{code: code, stdout: "", stderr: text}}

  # What is no news of a tab: too slow, no server, something else.
  defp no_answers do
    [
      {:error, :timeout},
      failed(4, "Error: no Rex server is running at unix:///tmp/none.sock"),
      failed(1, "Error: something else"),
      said("no json")
    ]
  end

  defp fails(pane, how), do: Process.put(:failures, %{pane => how})

  defp close(pane), do: Process.put(:closed, [pane | Process.get(:closed, [])])
  defp open(pane), do: Process.put(:closed, List.delete(Process.get(:closed, []), pane))

  defp answer(["window", "new" | _]), do: said(~s({"window_id":"tab-7","block_ids":["pane-7"]}))

  defp answer(["window", "ls", "-s", pane | _]) do
    tab = Map.get(Process.get(:tabs, %{}), pane, "tab-1")
    said(~s([{"window_id":"#{tab}"}]))
  end

  defp answer(["window", "close" | _]), do: said("")
  defp answer([what | _]) when what in ["split", "focus"], do: said("{}")

  defp answer(["block", "call" | _]),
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
