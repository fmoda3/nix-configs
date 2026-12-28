Code.require_file("../extension/chi-status-dashboard.ex", __DIR__)
ExUnit.start()

defmodule ChiStatusDashboardTest do
  use ExUnit.Case, async: true

  alias Chi.AI.Types.{AssistantMessage, Usage}
  alias Chi.Coding.Types.SessionEntry
  alias Chi.Ext.ChiStatusDashboard.{Data, Footer, RateLimits, Repo}
  alias Chi.Extension.API
  alias Chi.TUI.Core.Width

  test "totals include standalone entries without replacing the last assistant cache hit" do
    usage = Usage.zero()

    message =
      struct!(AssistantMessage, %{
        content: [],
        api: "test",
        provider: "test",
        model: "example",
        stop_reason: :stop,
        timestamp: 0,
        usage: %{usage | input: 25, cache_read: 75, output: 8, cost: %{usage.cost | total: 0.02}}
      })

    entries = [
      %SessionEntry.Message{id: "1", parent_id: nil, timestamp: "", message: message},
      %SessionEntry.Usage{
        id: "2",
        parent_id: "1",
        timestamp: "",
        kind: "warmup",
        provider: "test",
        model: "example",
        usage: %{usage | cache_write: 50}
      }
    ]

    assert %{cache_hit: 75.0, totals: totals} = Data.usage(entries)
    assert totals.input == 25
    assert totals.output == 8
    assert totals.cache_read == 75
    assert totals.cache_write == 50
    assert totals.cost.total == 0.02
  end

  test "git numstat sums text changes and ignores binary files" do
    assert Data.numstat("3\t1\tfile one\n-\t-\timage.png\n2\t4\told => new\n") == {5, 5}
  end

  test "Git polling leaves the index alone even when a tracked file's stat data changed" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "chi-dashboard-index-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    git = fn args ->
      assert {_, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    end

    git.(["init", "--quiet"])
    file = Path.join(dir, "tracked.txt")
    index = Path.join(dir, ".git/index")
    File.write!(file, "first\n")
    git.(["add", "tracked.txt"])

    git.([
      "-c",
      "user.name=Fixture",
      "-c",
      "user.email=fixture@example.invalid",
      "-c",
      "commit.gpgsign=false",
      "commit",
      "--quiet",
      "-m",
      "fixture"
    ])

    before = File.read!(index)
    File.touch!(file, {{2000, 1, 1}, {0, 0, 0}})
    ctx = %{cwd: dir, api: %API{path: __ENV__.file, server: self(), cwd: dir}}

    assert %{diff: {0, 0}} = Repo.load(ctx)
    assert File.read!(index) == before
    File.write!(file, "first\nsecond\n")
    assert %{diff: {1, 0}} = Repo.load(ctx)
    assert File.read!(index) == before
  end

  test "only quota windows with reported usage are rendered" do
    assert RateLimits.windows(:codex, %{
             "rate_limit" => %{
               "primary_window" => %{
                 "used_percent" => 32.5,
                 "limit_window_seconds" => 18_000,
                 "reset_at" => 3600
               },
               "secondary_window" => %{"used_percent" => nil}
             }
           }) == [{"5h", 32.5, 3600}]

    assert RateLimits.windows(:anthropic, %{
             "seven_day" => %{"utilization" => 41, "resets_at" => "1970-01-01T01:00:00Z"}
           }) == [{"7d", 41, 3600}]
  end

  test "panels pack or wrap without exceeding the terminal width" do
    footer = %Footer{
      model: "モデル\nwith a wide name",
      usage: Data.usage([]),
      limits: [{"5h", 50, 3600}],
      repo: %{branch: "feature", worktree: "dashboard", diff: {12, 3}}
    }

    context = %{
      assigns: %{footer_data: %{statuses: [{"another-extension", " Ready\nnow "}]}}
    }

    for width <- 1..150 do
      {lines, ^footer} = Footer.render(footer, width, context)
      assert lines != []

      assert Enum.all?(
               lines,
               &(Width.visible_width(&1) <= width and not String.contains?(&1, "\n"))
             )
    end

    {wide, _} = Footer.render(footer, 150, context)
    text = wide |> Enum.join("\n") |> Width.strip_ansi()
    assert text =~ "RATE LIMITS"
    assert text =~ "EXTENSIONS"
    assert text =~ "Ready now"
    assert text =~ "dashboard"
    assert text =~ "+12 -3"
  end

  test "quota percentages align the bars and Git diff counts sit against the top-right corner" do
    footer = %Footer{
      usage: Data.usage([]),
      limits: [{"5h", 9, 0}, {"7d", 100, 0}],
      repo: %{branch: "feature/a-long-branch-that-widens-the-box", worktree: nil, diff: {12, 3}}
    }

    {lines, _} = Footer.render(footer, 200, %{assigns: %{}})
    text = lines |> Enum.join("\n") |> Width.strip_ansi()

    assert text =~ "5h │   9% ░░░░░ • now"
    assert text =~ "7d │ 100% █████ • now"
    assert text =~ ~r/╭ GIT ─+ \+12 -3 ╮/u
  end

  test "footer uses Pi's Frappé RGB values independently of the active theme" do
    footer = %Footer{
      model: "Example model",
      thinking: :high,
      usage: Data.usage([]),
      context: %{tokens: 90, context_window: 100, percent: 90},
      limits: [{"5h", 50, nil}, {"7d", 75, nil}]
    }

    {lines, _} = Footer.render(footer, 200, %{assigns: %{}, theme: :unused})
    text = Enum.join(lines, "\n")

    assert text =~ "\e[38;2;165;173;206m╭"
    assert text =~ "\e[38;2;133;193;220m MODEL "
    assert text =~ "\e[38;2;140;170;238mExample model"
    assert text =~ "\e[38;2;153;209;219mhigh"
    assert text =~ "\e[38;2;186;187;241m↑0 ↓0 R0 W0"
    assert text =~ "\e[38;2;229;200;144m50%"
    assert text =~ "\e[38;2;239;159;118m75%"
    assert text =~ "\e[38;2;231;130;132m90%"
  end
end
