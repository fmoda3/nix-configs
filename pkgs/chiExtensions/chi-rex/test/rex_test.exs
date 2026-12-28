Code.require_file("../extension/chi-rex.ex", __DIR__)
ExUnit.start()

defmodule ChiRexTest do
  use ExUnit.Case, async: true
  alias Chi.Ext.ChiRex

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
end
