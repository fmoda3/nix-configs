Code.require_file("../extension/chi-working-indicator.tui.ex", __DIR__)
ExUnit.start()

defmodule ChiWorkingIndicatorTest do
  use ExUnit.Case, async: true

  alias Chi.Ext.ChiWorkingIndicator.TUI, as: Indicator
  alias Chi.TUI.Extension.Test
  alias Chi.TUI.Theme

  @close "\e[39m"

  test "the truecolor highlight moves while the spinner cycles independently" do
    frames = Indicator.frames("Baking...", "\e[38;2;100;150;200m", @close)
    assert length(frames) == 90
    assert [first, second | _] = frames
    assert ["⠋ Baking...", "⠙ Baking..."] = Test.plain([first, second])
    assert first =~ "\e[38;2;156;188;220mB"
    assert second =~ "\e[38;2;156;188;220ma"
    assert second =~ "\e[38;2;137;175;213mB"
  end

  test "indexed colors keep the spinner and verb without introducing RGB codes" do
    frames = Indicator.frames("Sautéing...", "\e[38;5;104m", @close)
    assert length(frames) == 10
    assert ["⠋ Sautéing..." | _] = Test.plain(frames)
    assert hd(frames) =~ "\e[38;5;104m"
    refute Enum.any?(frames, &String.contains?(&1, "\e[38;2;"))
  end

  test "faint theme colors reset intensity as well as foreground" do
    [first | _] = Indicator.frames("Baking...", "\e[38;2;100;150;200m\e[2m", "\e[22;39m")
    assert first =~ "\e[38;2;100;150;200m\e[2m⠋\e[22;39m"
    assert first =~ "\e[38;2;156;188;220m\e[2mB\e[22;39m"
  end

  test "the look follows the thinking level, at every level" do
    looks =
      for level <- ~w(off minimal low medium high xhigh max)a do
        view = Test.view(state: "Baking...", session: %{thinking_level: level})
        look = Indicator.working(view, 80)
        assert look[:interval_ms] == 90 and look[:text] == ""
        color = Theme.fg(view.theme, :"thinking_#{level}", "⠋")
        assert String.starts_with?(hd(look[:frames]), color)
        look
      end

    assert length(Enum.uniq(looks)) > 3
  end

  test "each run has a word of its own" do
    {:ok, word, _actions} = Indicator.init(Test.ctx())

    words =
      for _ <- 1..50, {:noreply, next} = Indicator.next_word(%{}, Test.ctx(), word), do: next

    assert Enum.all?([word | words], &String.ends_with?(&1, "..."))
    assert length(Enum.uniq(words)) > 10
  end
end
