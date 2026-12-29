Code.require_file("../extension/chi-status-dashboard.ex", __DIR__)
Code.require_file("../extension/chi-status-dashboard.tui.ex", __DIR__)
ExUnit.start()

defmodule ChiStatusDashboardTest do
  use ExUnit.Case, async: true

  import Chi.Action
  alias Chi.Extension.Test
  alias Chi.Ext.ChiStatusDashboard
  alias Chi.Ext.ChiStatusDashboard.{Quota, Repo, TUI}
  alias Chi.TUI.Extension.Test, as: Terminal

  # -- what is collected --------------------------------------------------------------

  test "git numstat sums text changes and ignores binary files" do
    assert Repo.numstat("3\t1\tfile one\n-\t-\timage.png\n2\t4\told => new\n") == {5, 5}
  end

  test "Git polling leaves the index alone even when a tracked file's stat data changed" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "chi-dashboard-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    git = fn args -> assert {_, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true) end

    git.(["init", "--quiet"])
    file = Path.join(dir, "tracked.txt")
    index = Path.join(dir, ".git/index")
    File.write!(file, "first\n")
    git.(["add", "tracked.txt"])

    git.(
      ~w(-c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false commit --quiet -m fixture)
    )

    job =
      Test.job(
        fn {:exec, "git", args, options} ->
          assert options[:timeout_ms] == 2500
          {out, code} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
          {:ok, %{stdout: out, stderr: "", code: code}}
        end,
        cwd: dir
      )

    before = File.read!(index)
    File.touch!(file, {{2000, 1, 1}, {0, 0, 0}})
    assert %{diff: [0, 0], worktree: nil} = Repo.load(job)
    assert File.read!(index) == before
    File.write!(file, "first\nsecond\n")
    assert %{diff: [1, 0]} = Repo.load(job)
    assert File.read!(index) == before
  end

  test "no repository, and a Git that takes too long" do
    assert Repo.load(Test.job(fn _ -> {:error, :timeout} end)) == %{git: false}
  end

  test "the windows of a subscription, from the providers' pages and Anthropic's headers" do
    assert Quota.windows("anthropic", %{
             "five_hour" => %{"utilization" => 32.5, "resets_at" => "1970-01-01T01:00:00+00:00"},
             "seven_day" => %{"utilization" => 8, "resets_at" => nil},
             "seven_day_opus" => nil
           }) == [
             %{label: "5h", used: 32.5, reset: 3600},
             %{label: "7d", used: 8, reset: nil}
           ]

    assert Quota.windows("openai-codex", %{
             "rate_limit" => %{
               "primary_window" => %{
                 "used_percent" => 12,
                 "limit_window_seconds" => 18_000,
                 "reset_at" => 3600
               },
               "secondary_window" => %{"used_percent" => 41, "limit_window_seconds" => 604_800}
             }
           }) == [
             %{label: "5h", used: 12, reset: 3600},
             %{label: "7d", used: 41, reset: nil}
           ]

    # the page has changed
    for provider <- ["anthropic", "openai-codex"],
        page <- [%{}, "<html>", [], %{"five_hour" => 3, "rate_limit" => %{"primary_window" => 1}}],
        do: assert(Quota.windows(provider, page) == [])

    assert Quota.headers(%{
             "anthropic-ratelimit-unified-5h-utilization" => "0.325",
             "anthropic-ratelimit-unified-5h-reset" => "3600"
           }) == [%{label: "5h", used: 32.5, reset: 3600}]

    assert Quota.headers(%{"content-type" => "text/event-stream"}) == []
  end

  # -- the session's part ---------------------------------------------------------------

  @here [%{id: "t1", kind: "tui", name: "tui@x", part?: true}]

  test "Git and the provider are asked while the dashboard is on and a terminal shows it" do
    {:ok, alone, actions} = ChiStatusDashboard.init(Test.ctx())
    assert Test.jobs(actions) == []
    edited = %{tool_name: "edit"}
    assert {:noreply, ^alone, []} = ChiStatusDashboard.tool_end(edited, Test.ctx(), alone)

    # chi's start, and a crash or /reload while a terminal is there
    come = &ChiStatusDashboard.clients_change(%{clients: @here}, Test.ctx(), &1)
    {:noreply, state, actions} = come.(alone)
    assert keys(actions) == ["repo", "limits"]
    assert {:noreply, ^state, []} = come.(state)
    {:ok, _, actions} = ChiStatusDashboard.init(Test.ctx(clients: @here))
    assert keys(actions) == ["repo", "limits"]

    {:noreply, ^state, actions} = ChiStatusDashboard.tool_end(edited, Test.ctx(), state)
    assert keys(actions) == ["repo"]
    look = &ChiStatusDashboard.handle_info(&1, Test.ctx(), &2)
    assert {:noreply, _, [ten, job]} = look.(:repo, state)
    assert ten == timer(10_000, :repo) and keys([job]) == ["repo"]
    assert {:noreply, _, [minute, job]} = look.(:limits, state)
    assert minute == timer(60_000, :limits) and keys([job]) == ["limits"]

    # off: only the timers go on
    {:noreply, off, [hidden, said]} = ChiStatusDashboard.switch("", Test.ctx(), state)
    assert hidden == publish("on", false) and said == notify("Status dashboard disabled")
    assert {:noreply, ^off, [_timer]} = look.(:repo, off)
    assert {:noreply, ^off, [_timer]} = look.(:limits, off)
    {:noreply, on, actions} = ChiStatusDashboard.switch(" ON ", Test.ctx(), off)
    assert on == state and keys(actions) == ["repo", "limits"]
    warning = notify("Usage: /status-dashboard [on|off]", level: :warning)
    assert ChiStatusDashboard.switch("maybe", Test.ctx(), on) == {:noreply, on, [warning]}
  end

  test "the quota: asked for with the account's sign-in, and quiet when there is no answer" do
    {:ok, _, actions} = ChiStatusDashboard.init(Test.ctx(clients: @here))
    [_repo, ask] = Test.jobs(actions)

    asked = fn provider, answer ->
      play = fn {:provider_request, ^provider, path, options} ->
        refute Keyword.has_key?(options, :sign_in)
        send(self(), path)
        answer
      end

      ask.(Test.job(play, model: %{provider: provider, id: "m"}))
    end

    page = %{"five_hour" => %{"utilization" => 9, "resets_at" => nil}}
    windows = [%{label: "5h", used: 9, reset: nil}]

    assert asked.("anthropic", {:ok, %{status: 200, body: page}}) ==
             [publish("limits.anthropic", windows)]

    assert_received "/api/oauth/usage"
    # what was known goes: signed out, or another page
    assert asked.("openai-codex", {:error, :no_sign_in}) == [publish("limits.openai-codex", [])]
    assert_received "/backend-api/wham/usage"

    assert asked.("openai-codex", {:ok, %{status: 200, body: "?"}}) ==
             [publish("limits.openai-codex", [])]

    # and stays: it may still be right
    for failed <- [{:ok, %{status: 429, body: ""}}, {:error, :timeout}, {:error, "no connection"}],
        do: assert(asked.("anthropic", failed) == [])

    nobody = Test.job(fn _ -> flunk("asked") end, model: %{provider: "faux", id: "m"})
    assert ask.(nobody) == []
    assert ask.(Test.job(fn _ -> flunk("asked") end)) == []
  end

  test "an answer of Anthropic makes the quota newer; another provider is asked at once" do
    {:ok, state, _} = ChiStatusDashboard.init(Test.ctx(clients: @here))
    headers = %{"anthropic-ratelimit-unified-7d-utilization" => "0.5"}
    windows = [%{label: "7d", used: 50.0, reset: nil}]

    assert ChiStatusDashboard.answered(%{headers: headers}, Test.ctx(), state) ==
             {:noreply, state, [publish("limits.anthropic", windows)]}

    assert ChiStatusDashboard.answered(%{headers: %{}}, Test.ctx(), state) == {:noreply, state}

    select = fn from, to ->
      event = %{model: %{provider: to}, previous_model: from && %{provider: from}}
      ChiStatusDashboard.model_select(event, Test.ctx(), state)
    end

    assert select.("anthropic", "anthropic") == {:noreply, state}
    assert {:noreply, ^state, actions} = select.("anthropic", "openai-codex")
    assert keys(actions) == ["limits"]
    assert {:noreply, ^state, [_job]} = select.(nil, "anthropic")
  end

  test "the agent's time is that of all runs" do
    {:ok, state, _} = ChiStatusDashboard.init(Test.ctx())
    {:noreply, state, _} = ChiStatusDashboard.agent_start(%{}, Test.ctx(), state)
    state = %{state | agent_since_ms: state.agent_since_ms - 5000, agent_ms: 1000}
    {:noreply, state, _} = ChiStatusDashboard.agent_end(%{}, Test.ctx(), state)
    assert state.agent_ms in 6000..6500 and state.agent_since_ms == nil
  end

  defp keys(actions), do: for(%{name: :job, data: %{key: key}} <- actions, do: key)

  # -- the footer -----------------------------------------------------------------------

  test "panels pack or wrap without exceeding the terminal width" do
    view =
      view(
        session: %{
          model: %{name: "モデル\nwith a wide name", provider: "p"},
          statuses: %{"another-extension" => " \e[31mReady\e[39m\nnow "}
        },
        shared: %{
          "limits.p": [%{label: "5h", used: 50, reset: 3600}],
          repo: %{branch: "feature", worktree: "dashboard", diff: [12, 3]}
        }
      )

    for width <- 1..150 do
      lines = TUI.dashboard(view, width)
      assert lines != []

      assert Enum.all?(
               lines,
               &(Chi.TUI.Line.width(&1) <= width and not String.contains?(&1, "\n"))
             )
    end

    text = text(view, 150)
    assert text =~ "RATE LIMITS"
    assert text =~ "EXTENSIONS"
    assert text =~ "Ready now"
    assert text =~ "dashboard"
    assert text =~ "+12 -3"
  end

  test "quota percentages align the bars and Git diff counts sit against the top-right corner" do
    limits = [%{label: "5h", used: 9, reset: 0}, %{label: "7d", used: 100, reset: 0}]
    repo = %{branch: "feature/a-long-branch-that-widens-the-box", worktree: nil, diff: [12, 3]}

    text =
      text(
        view(
          session: %{model: %{name: "x", provider: "p"}},
          shared: %{"limits.p": limits, repo: repo}
        ),
        200
      )

    assert text =~ "5h │   9% ░░░░░ • now"
    assert text =~ "7d │ 100% █████ • now"
    assert text =~ ~r/╭ GIT ─+ \+12 -3 ╮/u
  end

  test "the quota is that of the model's provider, and goes when its window has begun anew" do
    limits = %{
      "limits.a": [%{label: "5h", used: 9, reset: 100}],
      "limits.b": [%{label: "7d", used: 8, reset: nil}]
    }

    shown =
      &text(
        view([session: %{model: %{name: "x", provider: &1}}, shared: limits], &2),
        200
      )

    assert shown.("a", 0) =~ "9% ░░░░░ • 1m 40s"
    refute shown.("a", 0) =~ "7d"
    refute shown.("a", 200_000) =~ "RATE"
    assert shown.("b", 200_000) =~ "8% ░░░░░ "
    refute shown.("c", 0) =~ "RATE"
  end

  test "Pi's Frappé RGB values, independently of the theme" do
    view =
      view(
        session: %{
          model: %{name: "Example model", provider: "p"},
          thinking_level: :high,
          usage: %{
            input: 0,
            output: 0,
            cache_read: 0,
            cache_write: 0,
            cost: 0,
            cache_hit_rate: 75.0,
            context: %{tokens: 90, window: 100, percent: 90}
          }
        },
        shared: %{
          "limits.p": [%{label: "5h", used: 50, reset: nil}, %{label: "7d", used: 75, reset: nil}]
        }
      )

    text =
      %{view | theme: %{view.theme | mode: :truecolor}} |> TUI.dashboard(200) |> Enum.join("\n")

    assert text =~ "\e[38;2;165;173;206m╭"
    assert text =~ "\e[38;2;133;193;220m MODEL "
    assert text =~ "\e[38;2;140;170;238mExample model"
    assert text =~ "\e[38;2;153;209;219mhigh"
    assert text =~ "\e[38;2;186;187;241m↑0 ↓0 R0 W0"
    assert text =~ "\e[38;2;202;158;230mCH 75.0%"
    assert text =~ "\e[38;2;229;200;144m50%"
    assert text =~ "\e[38;2;239;159;118m75%"
    assert text =~ "\e[38;2;231;130;132m90%"
  end

  test "before anything is known, while it works, and long times" do
    assert text(view([]), 200) =~ "model    │ n/a"
    assert text(view([]), 200) =~ "branch │ …"
    assert text(view(session: %{git_branch: "main"}), 200) =~ "branch │ main"
    runtime = %{started_ms: 0, agent_since_ms: 3_590_000, agent_ms: 5000}
    text = text(view([shared: %{runtime: runtime}], 3_600_000), 200)
    assert text =~ "session │ 1h 0m 0s"
    assert text =~ "agent   │ ● 15s"
  end

  test "off: chi's own footer, and nothing is drawn each second" do
    alias Chi.TUI.Action
    {:ok, before, _actions} = TUI.init(Terminal.ctx())
    off = [shared: %{on: false}]
    assert TUI.dashboard(Terminal.view([state: before] ++ off), 80) == nil
    tick = Action.timer(1000, :tick)
    assert TUI.handle_info(:tick, Terminal.ctx(off), before) == {:noreply, before, [tick]}
    assert {:noreply, later, [^tick]} = TUI.handle_info(:tick, Terminal.ctx(), before - 1)
    assert later >= before
  end

  defp view(fields, now_ms \\ 0),
    do: Terminal.view([state: now_ms] ++ fields)

  defp text(view, width), do: view |> TUI.dashboard(width) |> Terminal.plain() |> Enum.join("\n")
end
