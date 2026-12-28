Code.require_file("../extension/chi-working-indicator.ex", __DIR__)
ExUnit.start()

defmodule ChiWorkingIndicatorTest do
  use ExUnit.Case, async: true

  alias Chi.Ext.ChiWorkingIndicator
  alias Chi.TUI.Core.Width

  test "the truecolor highlight moves while the spinner cycles independently" do
    indicator = ChiWorkingIndicator.indicator("Baking...", "\e[38;2;100;150;200m")
    assert indicator[:interval_ms] == 90
    assert length(indicator[:frames]) == 90
    assert [first, second | _] = indicator[:frames]
    assert Width.strip_ansi(first) == "⠋ Baking..."
    assert Width.strip_ansi(second) == "⠙ Baking..."
    assert first =~ "\e[38;2;156;188;220mB"
    assert second =~ "\e[38;2;156;188;220ma"
    assert second =~ "\e[38;2;137;175;213mB"
  end

  test "indexed colors keep the spinner and verb without introducing RGB codes" do
    assert [frames: frames, interval_ms: 90] =
             ChiWorkingIndicator.indicator("Sautéing...", "\e[38;5;104m")

    assert length(frames) == 10
    assert Width.strip_ansi(hd(frames)) == "⠋ Sautéing..."
    assert hd(frames) =~ "\e[38;5;104m"
    refute Enum.any?(frames, &String.contains?(&1, "\e[38;2;"))
  end

  test "faint theme colors reset intensity as well as foreground" do
    assert [frames: [first | _], interval_ms: 90] =
             ChiWorkingIndicator.indicator("Baking...", "\e[38;2;100;150;200m\e[2m")

    assert first =~ "\e[38;2;100;150;200m\e[2m⠋\e[22;39m"
    assert first =~ "\e[38;2;156;188;220m\e[2mB\e[22;39m"
  end
end
