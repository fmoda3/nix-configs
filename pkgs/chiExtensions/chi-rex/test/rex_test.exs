Code.require_file("../extension/chi-rex.ex", __DIR__)
Code.require_file("../extension/chi-rex.tui.ex", __DIR__)
ExUnit.start()

defmodule ChiRexTest do
  # (one test changes REX_BLOCK of this VM)
  use ExUnit.Case, async: false

  import Chi.Action
  alias Chi.Ext.ChiRex
  alias Chi.Extension.Test

  test "pane placement defaults below and targets the inherited block explicitly" do
    assert {:ok,
            ["split", "-s", "pane", "-b", "pane", "--split=below", "-c", "/with space", "--json"]} =
             ChiRex.shell_args("pane", "/with space", "")

    assert {:error, _} = ChiRex.shell_args("pane", "/tmp", "up")
  end

  test "UUIDs don't become labels, and long names fit Rex's limit" do
    assert ChiRex.readable_name("  Fix redirect  ") == "Fix redirect"
    assert ChiRex.readable_name("  0193a7f0-0000-7000-8000-00000000006c  ") == ""
    assert String.length(ChiRex.readable_name(String.duplicate("a", 140))) == 128
  end

  test "read exit codes without mistaking timeout responses for exit" do
    assert ChiRex.exit_code(%{"payload" => %{"exit_code" => 0}}) == 0
    assert ChiRex.exit_code(%{"code" => 130}) == 130
    assert ChiRex.exit_code(%{"status" => "timeout"}) == nil
    assert ChiRex.tail("first\nlast", 1) == "last"
  end

  # -- where the terminals are ----------------------------------------------------------

  test "nothing is there until a terminal in a pane says so; a command is for the pane it was typed in" do
    {:ok, state, actions} = ChiRex.init(ctx("t1"))
    assert Test.names(actions) == [:subscribe, :subscribe, :subscribe]

    {{:job, _ask}, state, actions} = here("one", ctx("t1"), state)
    assert Test.names(actions) == [:tool, :tool, :tool, :command, :command]
    {{:job, _ask}, state, []} = here("two", ctx("t2"), state)

    # a run belongs to the terminal that has begun it; one that nobody has begun to the last one
    runs = &ChiRex.handle_request(:runs, &1, state)
    assert {:reply, {"one", %{}}, ^state} = runs.(ctx("t1"))
    assert {:reply, {"two", %{}}, ^state} = runs.(ctx("t2"))
    assert {:reply, {"two", %{}}, ^state} = runs.(ctx(nil))

    for {client, pane} <- [{"t1", "one"}, {"t2", "two"}] do
      {:reply, {:job, run}, ^state} = ChiRex.shell("right", ctx(client), state)
      job = Test.job(fn {:exec, "rex", args, _} -> tell(args, {:error, "no rex"}) end)
      assert run.(job) == [notify("Rex: no rex", level: :error)]
      assert_received ["split", "-s", ^pane, "-b", ^pane, "--split=right" | _]
    end

    assert {:reply, {:job, diff}, ^state} = ChiRex.diff("--stat x", ctx("t1"), state)
    fine = fn {:exec, "rex", args, _} -> tell(args, ok("{}")) end
    assert diff.(Test.job(fine)) == []
    assert_received ["window", "new", "-s", "one", "Diff" | rest]
    assert Enum.take(rest, -3) == ["sh", "--stat", "x"]
  end

  test "the terminal's part says its pane, again after a crash of the other part, and nothing outside of Rex" do
    alias Chi.TUI.{Action, Extension}
    alias Extension.Test, as: Terminal
    # (this test may itself run in a pane)
    before = System.get_env("REX_BLOCK")
    on_exit(fn -> if before, do: System.put_env("REX_BLOCK", before) end)
    System.delete_env("REX_BLOCK")
    assert {:ok, nil, [_observer]} = ChiRex.TUI.init(Terminal.ctx())
    System.put_env("REX_BLOCK", "pane")
    here = Action.request(%{pane: "pane"})
    assert {:ok, nil, [_observer, ^here]} = ChiRex.TUI.init(Terminal.ctx())
    again = &ChiRex.TUI.restarted(%{status: &1}, Terminal.ctx(), nil)
    assert again.(:restarted) == {:noreply, nil, [here]}
    assert again.(:gone) == {:noreply, nil}
    unless before, do: System.delete_env("REX_BLOCK")
  end

  test "what Rex says is in the prompt; the terminal's answer waits for it" do
    {:ok, state, _} = ChiRex.init(ctx("t1"))
    {{:job, ask}, state, _} = here("one", ctx("t1"), state)

    play = fn
      {:exec, "env", ["REX_BLOCK=one", "rex", "__internal", "session-start" | rest], options} ->
        assert List.last(rest) == "--feature-session-naming=false" and
                 options[:timeout_ms] == 5000

        ok(" <rex>\n")

      {:call, said} ->
        tell(said, :ok)
    end

    assert ask.(Test.job(play, settings: %{session_naming: false})) == :ok
    assert_received {:context, "<rex>"}
    {:reply, :ok, state} = ChiRex.handle_request({:context, "<rex>"}, ctx("t1"), state)
    section = &{:reply, {:ok, %{sections: %{"rex" => &1}}}, &2}
    assert ChiRex.sections(%{}, ctx("t1"), state) == section.("<rex>", state)

    # no Rex, or nothing to say
    failed =
      Test.job(fn {:exec, _, _, _} -> {:error, "no rex"} end, settings: %{session_naming: true})

    assert ask.(failed) == :ok
    {:ok, state, _} = ChiRex.init(ctx("t1"))
    {:reply, :ok, state} = ChiRex.handle_request({:context, ""}, ctx("t1"), state)
    assert ChiRex.sections(%{}, ctx("t1"), state) == section.(nil, state)
  end

  # -- names ------------------------------------------------------------------------------

  test "the model names the session until the user does" do
    {:ok, state, _} = ChiRex.init(ctx("t1"))

    ask = fn name, now, state ->
      ChiRex.handle_request({:name, name}, ctx("t1", session: %{name: now}), state)
    end

    assert {:reply, {:ok, "Session named Fix it."}, state, [action]} =
             ask.(" Fix it ", nil, state)

    assert action == set_session_name("Fix it")
    assert {:reply, {:ok, _}, _, _} = ask.("Better", "Fix it", state)
    assert {:reply, {:error, "Not renamed" <> _}, _} = ask.("Better", "The user's", state)
    assert {:reply, {:error, "Use a readable" <> _}, _} = ask.("  ", nil, state)
  end

  test "the panes are labelled with the session's name, and cleared at the end" do
    named = &ctx("t1", session: %{name: &1})
    {:ok, state, _} = ChiRex.init(ctx("t1"))
    {_job, state, actions} = here("one", named.("One"), state)
    assert labels(actions) == [{"one", "One"}]
    {_job, state, actions} = here("two", ctx("t2", session: %{name: "One"}), state)
    assert labels(actions) == [{"two", "One"}]

    # one after the other, and the last one stays
    {:noreply, state, actions} = ChiRex.look_again(%{name: " Two "}, named.(" Two "), state)
    assert labels(actions) == [{"one", "Two"}, {"two", "Two"}]
    assert for(action <- actions, do: action.data.key) == ["label one", "label two"]
    assert {:noreply, ^state, []} = ChiRex.look_again(%{name: "Two"}, named.("Two"), state)

    assert labels(ChiRex.terminate(:end, named.("Two"), state)) == [{"one", ""}, {"two", ""}]
    assert ChiRex.terminate(:reload, named.("Two"), state) == []

    {:noreply, state, actions} = ChiRex.look_again(%{name: nil}, named.(nil), state)
    assert labels(actions) == [{"one", ""}, {"two", ""}]
    {:reply, :ok, state} = ChiRex.handle_request({:cleared, "one"}, named.(nil), state)
    {:reply, :ok, state} = ChiRex.handle_request({:cleared, "two"}, named.(nil), state)
    assert ChiRex.terminate(:end, named.(nil), state) == []
  end

  defp labels(actions) do
    for run <- Test.jobs(actions) do
      play = fn
        {:exec, "rex", ["api", "call", "-s", _, "session.set_block_label", json], _} ->
          tell({:label, JSON.decode!(json)}, {:error, "whatever"})

        {:call, {:cleared, _pane}} ->
          :ok
      end

      assert run.(Test.job(play)) == []
    end

    labelled([])
  end

  defp labelled(found) do
    receive do
      {:label, %{"block_id" => pane, "label" => label}} -> labelled([{pane, label} | found])
    after
      0 -> Enum.sort(found)
    end
  end

  # -- commands of the model ----------------------------------------------------------------

  test "run_in_pane: closes what has ended, splits by the width, waits and reports" do
    old = %{id: "run-1", pane: "p1", command: "ls"}
    run = %{old | id: "run-2", pane: "p2", command: "make"}

    job =
      play(fn
        {:call, :runs} -> {"main", %{"run-1" => old}}
        {:call, {:forget, "run-1"}} -> :ok
        {:call, {:add, "p2", "make"}} -> run
        {:on_abort, _interrupt} -> :ok
        {:act, action} -> beside(action, &rex/2)
        {:exec, "rex", args, options} -> rex(args, options)
      end)

    assert ChiRex.run_in_pane(%{"command" => "make", "cwd" => "sub"}, job) ==
             {:ok, "run-2 exited with status 0.\n\nprinted"}

    assert_received {:rex, ["block", "close", "-s", "p1", "p1"], _}
    assert_received {:rex, ["split" | split], _}
    assert "--split=right" in split and "/work/sub" in split and List.last(split) == "make"
    assert_received {:rex, ["wait", "-s", "p2", "p2", "--for", "600s", "--json"], options}
    assert options[:timeout_ms] == 603_000
  end

  test "Escape: Ctrl+C goes to the pane, and the end is still watched; before it opens nothing does" do
    run = %{id: "run-1", pane: "p2", command: "make"}

    play = fn
      {:call, :runs} -> {"main", %{}}
      {:call, {:add, "p2", "make"}} -> run
      {:call, {:watch, ^run}} -> tell(:watched, :ok)
      {:act, action} -> beside(action, &rex/2)
      {:on_abort, interrupt} -> send(self(), {:interrupt, interrupt})
      {:exec, "rex", _, _} -> {:error, :aborted}
    end

    assert ChiRex.run_in_pane(%{"command" => "make"}, play(play, aborted?: true)) ==
             {:error, "aborted"}

    refute_received {:rex, ["split" | _], _}

    # (the played job can not be aborted in the middle: only what it leaves is looked at)
    ChiRex.run_in_pane(%{"command" => "make"}, play(play))
    assert_received {:rex, ["split" | _], _}
    assert_received :watched
    assert_received {:interrupt, interrupt}
    assert interrupt.(play(fn {:exec, "rex", args, options} -> rex(args, options) end)) == :ok
    assert_received {:rex, ["send-key", "-s", "p2", "-b", "p2", "ctrl+c"], _}
  end

  test "check_pane stop: closes the pane when the command has ended, else goes on watching" do
    run = %{id: "run-1", pane: "p2", command: "make"}

    stop = fn code ->
      ChiRex.check_pane(
        %{"run" => "run-1", "action" => "stop"},
        play(fn
          {:call, :runs} -> {"main", %{"run-1" => run}}
          {:call, asked} -> send(self(), asked)
          {:exec, "rex", ["wait" | _], _} -> {:ok, %{code: 0, stdout: code, stderr: ""}}
          {:exec, "rex", args, options} -> rex(args, options)
        end)
      )
    end

    assert stop.(~s({"exit_code":0})) == {:ok, "run-1 exited with status 0.\n\nprinted"}
    assert_received {:unwatch, ^run}
    assert_received {:forget, "run-1"}
    assert {:ok, "Sent Ctrl+C;" <> _} = stop.("{}")
    assert_received {:watch, ^run}
    refute_received {:forget, _}
    job = play(fn {:call, :runs} -> {"main", %{}} end)
    assert ChiRex.check_pane(%{"run" => "run-9"}, job) == {:error, "Unknown run run-9."}
  end

  test "the end of a watched command: into the run, for the next prompt, or nothing" do
    {:ok, state, _} = ChiRex.init(ctx("t1"))
    run = %{id: "run-1", pane: "p1", command: "make"}
    {:reply, :ok, state, [_job]} = ChiRex.handle_request({:watch, run}, ctx("t1"), state)
    {:reply, :ok, ^state} = ChiRex.handle_request({:watch, run}, ctx("t1"), state)

    ended = fn code, busy? ->
      ChiRex.handle_request({:ended, run, code, "a\nb"}, ctx("t1", busy?: busy?), state)
    end

    text = &"run-1 (make) exited with status #{&1}.\n\na\nb"

    assert {:reply, :ok, _, [steer]} = ended.(0, true)
    assert steer == send_message("chi-rex-run", text.(0), wake: true, deliver: :steer)
    assert {:reply, :ok, _, [warning, later]} = ended.(2, false)
    assert warning == notify("run-1 (make) exited with status 2.", level: :warning)
    assert later == send_message("chi-rex-run", text.(2))
    assert {:reply, :ok, _, []} = ended.(130, false)
    assert {:reply, :ok, _, []} = ended.(nil, false)
    # what stops it reports its end
    {:reply, :ok, unwatched} = ChiRex.handle_request({:unwatch, run}, ctx("t1"), state)

    assert {:reply, :ok, _, []} =
             ChiRex.handle_request({:ended, run, 0, ""}, ctx("t1"), unwatched)

    # closed by check_pane meanwhile
    {:reply, :ok, state} = ChiRex.handle_request({:forget, "run-1"}, ctx("t1"), state)
    assert {:reply, :ok, _, []} = ChiRex.handle_request({:ended, run, 0, ""}, ctx("t1"), state)
  end

  # -- windows come and go --------------------------------------------------------------------
  # Sessions are played (`:a`, `:b`): who is there, and what their jobs do in one Rex, which knows which panes are open and their labels.

  test "one of two windows leaves: its pane has no label, and nothing opens there any more" do
    begin(:a, "Fix it")
    comes(:a, "t1", "one")
    comes(:a, "t2", "two")
    assert labels_now() == %{"one" => "Fix it", "two" => "Fix it"}

    leaves(:a, "t2")
    assert labels_now() == %{"one" => "Fix it"}
    # a run that nobody has begun, or the one who has left
    assert opened_beside(:a, nil) == "one"
    assert opened_beside(:a, "t2") == "one"

    rename(:a, "Done")
    assert labels_now() == %{"one" => "Done"}
  end

  test "two windows in one pane: it keeps its label until both have left" do
    begin(:a, "Fix it")
    comes(:a, "t1", "one")
    comes(:a, "t2", "one")
    leaves(:a, "t1")
    assert labels_now() == %{"one" => "Fix it"}
    leaves(:a, "t2")
    assert labels_now() == %{}
  end

  test "no window in Rex: tools and commands stay and say so, and one that comes back changes neither them nor the prompt" do
    begin(:a, "Fix it")
    assert :tool in comes(:a, "t1", "one")
    comes(:a, "t2", "two")
    assert prompt(:a) == "<rex one>"
    leaves(:a, "t1")
    leaves(:a, "t2")
    assert labels_now() == %{}

    none = "No Rex window is attached to this session now."
    assert ChiRex.run_in_pane(%{"command" => "make"}, job_of(:a, nil)) == {:error, none}

    for command <- [&ChiRex.shell/3, &ChiRex.diff/3] do
      assert {:noreply, _, [warning]} = command.("", ctx_of(:a, "ghostty"), state(:a))
      assert warning == notify(none, level: :warning)
    end

    assert comes(:a, "t3", "three") == [:job]
    assert labels_now() == %{"three" => "Fix it"}
    assert opened_beside(:a, "t3") == "three"
    assert opened_beside(:a, nil) == "three"
    assert prompt(:a) == "<rex one>"
  end

  test "asked from a window outside of Rex: in the Rex window that came last" do
    begin(:a, nil)
    comes(:a, "t1", "one")
    comes(:a, "t2", "two")
    comes(:a, "ghostty", nil)
    assert opened_beside(:a, "ghostty") == "two"
    leaves(:a, "t2")
    assert opened_beside(:a, "ghostty") == "one"
  end

  test "a new session in the pane keeps its label, whatever becomes of the old one" do
    begin(:a, "Old")
    begin(:b, "New")
    comes(:a, "t1", "one")
    leaves(:a, "t1")
    comes(:b, "t9", "one")
    rename(:a, "Older")
    assert labels_now() == %{"one" => "New"}
    ends(:a, :end)
    assert labels_now() == %{"one" => "New"}
    ends(:b, :end)
    assert labels_now() == %{}
  end

  test "a window goes to another session in its pane: the new label stays, also when the old one is cleared later" do
    begin(:a, "Old")
    begin(:b, "New")
    comes(:a, "t1", "one")
    Process.put(:held, [])
    leaves(:a, "t1")
    [clear] = Process.delete(:held)
    comes(:b, "t1", "one")
    clear.()
    assert labels_now() == %{"one" => "New"}
    # and back again
    leaves(:b, "t1")
    comes(:a, "t1", "one")
    assert labels_now() == %{"one" => "Old"}
    leaves(:a, "t1")
    assert labels_now() == %{}
  end

  test "the news of who is there may come before or after what a window says itself" do
    begin(:a, "Fix it")
    # it speaks before the extension knows of it
    asks(:a, "t1", %{"pane" => "one"})
    there(:a, ["t1"])
    assert labels_now() == %{"one" => "Fix it"}
    # it was away and is back, and has said so, before the news of its leaving is heard
    asks(:a, "t1", %{"pane" => "two"})
    there(:a, [])
    there(:a, ["t1"])
    assert labels_now() == %{"two" => "Fix it"}
    assert opened_beside(:a, "t1") == "two"
    # its word comes after it has left
    there(:a, [])
    asks(:a, "t1", %{"pane" => "one"})
    assert labels_now() == %{}
  end

  test "/reload: the windows that are there say their panes again; one that has left is not there" do
    begin(:a, "Fix it")
    comes(:a, "t1", "one")
    comes(:a, "t2", "two")
    leaves(:a, "t2")
    ends(:a, :reload)
    assert labels_now() == %{"one" => "Fix it"}

    begin(:a, "Fix it", ["t1"])
    assert :tool in asks(:a, "t1", %{"pane" => "one"})
    assert opened_beside(:a, nil) == "one"
    leaves(:a, "t1")
    assert labels_now() == %{}
  end

  test "the session ends, or is reloaded, while the label of a pane just left is being cleared: it is cleared all the same" do
    for reason <- [:end, :reload] do
      begin(:a, "Fix it")
      comes(:a, "t1", "one")
      # (the end stops the job before it has done anything)
      Process.put(:held, [])
      leaves(:a, "t1")
      Process.delete(:held)
      assert labels_now() == %{"one" => "Fix it"}
      ends(:a, reason)
      assert labels_now() == %{}
    end
  end

  test "a run goes on when its window has left and the pane is closed: read, wait, stop, and its end is told" do
    begin(:a, nil)
    comes(:a, "t1", "one")
    run = %{"command" => "make", "wait" => false}
    assert {:ok, "run-1 " <> _} = ChiRex.run_in_pane(run, job_of(:a, "t1"))
    # (its end is watched)
    assert [watch] = Process.get(:watches)
    leaves(:a, "t1")
    close("one")

    for action <- ["read", "wait"] do
      assert {:ok, "run-1 exited with status 0.\n\nprinted"} =
               ChiRex.check_pane(%{"run" => "run-1", "action" => action}, job_of(:a, nil))
    end

    assert watch.(job_of(:a, nil)) == []
    assert_received {:actions, [:send_message]}

    assert {:ok, "run-1 exited" <> _} =
             ChiRex.check_pane(%{"run" => "run-1", "action" => "stop"}, job_of(:a, nil))

    refute "run-pane" in Process.get(:open)
  end

  # -- the played sessions

  # (`there`: who is there already)
  defp begin(session, name, there \\ []) do
    if Process.get(:open) == nil, do: Process.put(:open, ["one", "two", "three"])

    ctx =
      Test.ctx(session: %{id: session, name: name}, clients: clients(there), settings: settings())

    {:ok, state, actions} = ChiRex.init(ctx)
    heard = for %{name: :subscribe, data: %{event: event} = data} <- actions, do: {event, data}
    Process.put(session, %{state: state, there: there, name: name, heard: Map.new(heard)})
    Test.names(actions)
  end

  # A window: it is there, and its part says in which pane, if in one. The names of what is wanted then.
  defp comes(session, id, pane) do
    there(session, Process.get(session).there ++ [id])
    if pane, do: asks(session, id, %{"pane" => pane}), else: []
  end

  defp leaves(session, id), do: there(session, Process.get(session).there -- [id])

  defp there(session, ids) do
    put(session, :there, ids)
    happens(session, :clients_change, %{clients: clients(ids)})
  end

  defp rename(session, name) do
    put(session, :name, name)
    happens(session, :session_info_changed, %{name: name})
  end

  defp happens(session, event, fields) do
    case Process.get(session).heard do
      %{^event => %{fun: handler}} ->
        event = Map.put(fields, :type, event)
        carry_out(session, handler.(event, ctx_of(session, nil), state(session)))

      _not_heard ->
        []
    end
  end

  defp asks(session, id, request) do
    returned = ChiRex.handle_request(request, ctx_of(session, id), state(session))
    with {:reply, {:job, answer}, _, _} <- returned, do: Process.put(:answer, answer)
    names = carry_out(session, returned)
    if answer = Process.delete(:answer), do: answer.(job_of(session, id))
    names
  end

  defp ends(session, reason) do
    actions = ChiRex.terminate(reason, ctx_of(session, nil), state(session))
    carry_out(session, {:noreply, state(session), actions})
  end

  # Labels are given at once, unless `:held` takes them; what watches a run is kept.
  defp carry_out(session, returned) do
    {state, actions} =
      case returned do
        {:noreply, state} -> {state, []}
        {:noreply, state, actions} -> {state, actions}
        {:reply, _answer, state} -> {state, []}
        {:reply, _answer, state, actions} -> {state, actions}
      end

    put(session, :state, state)

    for %{name: :job, data: %{fun: fun} = data} <- actions do
      cond do
        data[:key] == nil ->
          Process.put(:watches, [fun | Process.get(:watches, [])])

        held = Process.get(:held) ->
          Process.put(:held, [fn -> fun.(job_of(session, nil)) end | held])

        true ->
          fun.(job_of(session, nil))
      end
    end

    Test.names(actions)
  end

  defp job_of(session, id) do
    play = fn
      {:call, request} ->
        returned = ChiRex.handle_request(request, ctx_of(session, id), state(session))
        names = carry_out(session, returned)
        if match?({:ended, _, _, _}, request), do: send(self(), {:actions, names})
        elem(returned, 1)

      {:act, %{data: %{fun: fun}}} ->
        fun.(job_of(session, id))
        {:ok, nil}

      {:on_abort, _step} ->
        :ok

      {:exec, "env", ["REX_BLOCK=" <> pane | _], _} ->
        ok("<rex #{pane}>")

      {:exec, "rex", args, _} ->
        in_rex(args)
    end

    Test.job(play, session: %{name: Process.get(session).name}, settings: settings())
  end

  # Rex finds a session by any pane in it that is open.
  defp in_rex(args) do
    pane = Enum.at(args, Enum.find_index(args, &(&1 == "-s")) + 1)

    if pane in Process.get(:open),
      do: args |> done(pane) |> ok(),
      else: {:ok, %{code: 1, stdout: "", stderr: "no block #{pane}"}}
  end

  defp done(["api", "call", "-s", _, "session.set_block_label", data], _pane) do
    %{"block_id" => pane, "label" => label} = JSON.decode!(data)
    Process.put(:labels, Map.put(Process.get(:labels, %{}), pane, label))
    "{}"
  end

  defp done(["split" | _], pane) do
    Process.put(:beside, pane)
    Process.put(:open, ["run-pane" | Process.get(:open)])
    ~s({"block_ids":["run-pane"]})
  end

  defp done(["block", "close" | _], pane) do
    close(pane)
    "{}"
  end

  defp done(["wait" | _], _pane), do: ~s({"exit_code":0})
  defp done(["capture" | _], _pane), do: "printed"

  # (the command goes on until it is asked for again)
  defp done([_, _, _, _, _, _, "process"], _pane),
    do: if(Process.put(:asked?, true), do: ~s({"last_exit":{"exit_code":0}}), else: "{}")

  defp done(_other, _pane), do: "{}"

  defp close(pane), do: Process.put(:open, List.delete(Process.get(:open), pane))

  # In which pane `/rex-shell` of the terminal `id` opens another one.
  defp opened_beside(session, id) do
    {:reply, {:job, run}, _} = ChiRex.shell("", ctx_of(session, id), state(session))
    assert run.(job_of(session, id)) == []
    Process.get(:beside)
  end

  defp prompt(session) do
    {:reply, {:ok, %{sections: %{"rex" => text}}}, _} =
      ChiRex.sections(%{}, ctx_of(session, nil), state(session))

    text
  end

  defp labels_now, do: Map.reject(Process.get(:labels, %{}), fn {_pane, label} -> label == "" end)

  defp ctx_of(session, id) do
    %{name: name, there: there} = Process.get(session)
    ctx(id, session: %{id: session, name: name}, clients: clients(there))
  end

  defp state(session), do: Process.get(session).state
  defp put(session, key, value), do: Process.put(session, %{Process.get(session) | key => value})
  defp clients(ids), do: for(id <- ids, do: %{id: id, kind: "tui", name: nil, part?: true})
  defp settings, do: %{session_naming: true}

  defp rex(args, options) do
    send(self(), {:rex, args, options})

    out =
      case args do
        ["split" | _] -> ~s({"block_ids":["p2"]})
        ["wait" | _] -> ~s({"exit_code":0})
        ["capture" | _] -> "printed"
        [_, _, _, _, _, _, "size"] -> ~s({"columns":200})
        [_, _, _, _, _, "p1", "process"] -> ~s({"last_exit":{"exit_code":0}})
        _ -> "{}"
      end

    {:ok, %{code: 0, stdout: out, stderr: ""}}
  end

  defp play(fun, options \\ []), do: Test.job(fun, [cwd: "/work"] ++ options)

  # A job for which nobody waits: here it runs at once.
  defp beside(%{name: :job, data: %{fun: fun}}, rex) do
    assert fun.(play(fn {:exec, "rex", args, options} -> rex.(args, options) end)) == []
    {:ok, nil}
  end

  defp here(pane, ctx, state) do
    case ChiRex.handle_request(%{"pane" => pane}, ctx, state) do
      {:reply, answer, state, actions} -> {answer, state, actions}
    end
  end

  defp tell(said, answer) do
    send(self(), said)
    answer
  end

  defp ok(text), do: {:ok, %{code: 0, stdout: text, stderr: ""}}

  defp ctx(client, options \\ []) do
    Test.ctx(
      [
        asks: :now,
        clients: for(id <- ["t1", "t2"], do: %{id: id, kind: "tui", name: nil, part?: true}),
        settings: %{session_naming: true}
      ]
      |> Keyword.merge(options)
      |> Keyword.merge(if(client, do: [client: %{id: client, kind: "tui", name: nil}], else: []))
    )
  end
end
