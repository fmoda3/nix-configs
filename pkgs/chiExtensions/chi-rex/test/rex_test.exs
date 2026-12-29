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
    assert Test.names(actions) == [:subscribe, :subscribe]

    {{:job, _ask}, state, actions} = here("one", ctx("t1"), state)
    assert Test.names(actions) == [:tool, :tool, :tool, :command, :command]
    {{:job, _ask}, state, []} = here("two", ctx("t2"), state)

    # a run belongs to the terminal that has begun it; one that nobody has begun to the last one
    runs = &ChiRex.handle_request(:runs, &1, state)
    assert {:reply, {"one", %{}}, ^state} = runs.(ctx("t1"))
    assert {:reply, {"two", %{}}, ^state} = runs.(ctx("t2"))
    assert {:reply, {"two", %{}}, ^state} = runs.(Test.ctx())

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
    assert labels(actions) == [{"one", "One"}, {"two", "One"}]

    # one after the other, and the last one stays
    {:noreply, ^state, [job] = actions} = ChiRex.renamed(%{name: " Two "}, named.("Two"), state)
    assert labels(actions) == [{"one", "Two"}, {"two", "Two"}] and job.data.key == "label"

    assert labels(ChiRex.terminate(:end, named.("Two"), state)) == [{"one", ""}, {"two", ""}]
    assert ChiRex.terminate(:reload, named.("Two"), state) == []
    assert ChiRex.terminate(:end, named.(nil), state) == []
  end

  defp labels(actions) do
    for run <- Test.jobs(actions) do
      play = fn {:exec, "rex", ["api", "call", "-s", _, "session.set_block_label", json], _} ->
        tell({:label, JSON.decode!(json)}, {:error, "whatever"})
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
    old = %{id: "run-1", pane: "p1", command: "ls", block: "main"}
    run = %{old | id: "run-2", pane: "p2", command: "make"}

    job =
      play(fn
        {:call, :runs} -> {"main", %{"run-1" => old}}
        {:call, {:forget, "run-1"}} -> :ok
        {:call, {:add, "main", "p2", "make"}} -> run
        {:on_abort, _interrupt} -> :ok
        {:act, action} -> beside(action, &rex/2)
        {:exec, "rex", args, options} -> rex(args, options)
      end)

    assert ChiRex.run_in_pane(%{"command" => "make", "cwd" => "sub"}, job) ==
             {:ok, "run-2 exited with status 0.\n\nprinted"}

    assert_received {:rex, ["block", "close", "-s", "main", "p1"], _}
    assert_received {:rex, ["split" | split], _}
    assert "--split=right" in split and "/work/sub" in split and List.last(split) == "make"
    assert_received {:rex, ["wait", "-s", "main", "p2", "--for", "600s", "--json"], options}
    assert options[:timeout_ms] == 603_000
  end

  test "Escape: Ctrl+C goes to the pane, and the end is still watched; before it opens nothing does" do
    run = %{id: "run-1", pane: "p2", command: "make", block: "main"}

    play = fn
      {:call, :runs} -> {"main", %{}}
      {:call, {:add, "main", "p2", "make"}} -> run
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
    assert_received {:rex, ["send-key", "-s", "main", "-b", "p2", "ctrl+c"], _}
  end

  test "check_pane stop: closes the pane when the command has ended, else goes on watching" do
    run = %{id: "run-1", pane: "p2", command: "make", block: "main"}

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
    run = %{id: "run-1", pane: "p1", command: "make", block: "main"}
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
        client: %{id: client, kind: "tui", name: nil},
        settings: %{session_naming: true}
      ]
      |> Keyword.merge(options)
    )
  end
end
