defmodule Chi.Ext.ChiOrchestrate.TUI do
  @moduledoc "Tells the other part that a terminal is there, and in which Rex pane, which only the terminal knows: that is where the tabs of workers are opened."

  use Chi.TUI.Extension, api: "1.0"

  @impl Chi.TUI.Extension
  def init(_ctx), do: {:ok, nil, [on(:session_part, &restarted/3), here()]}

  # After a crash the other part knows nothing any more.
  @doc false
  def restarted(%{status: :restarted}, _ctx, state), do: {:noreply, state, [here()]}
  def restarted(_gone, _ctx, state), do: {:noreply, state}

  defp here do
    pane = System.get_env("REX_BLOCK")
    request(%{pane: if(pane != "", do: pane)})
  end
end
