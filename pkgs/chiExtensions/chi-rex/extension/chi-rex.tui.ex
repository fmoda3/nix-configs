defmodule Chi.Ext.ChiRex.TUI do
  @moduledoc "Tells the other part in which Rex pane this terminal is, which only the terminal knows."

  use Chi.TUI.Extension, api: "1.0"

  @impl Chi.TUI.Extension
  def init(_ctx), do: {:ok, nil, [on(:session_part, &restarted/3) | here()]}

  # After a crash the other part knows nothing any more.
  @doc false
  def restarted(%{status: :restarted}, _ctx, state), do: {:noreply, state, here()}
  def restarted(_gone, _ctx, state), do: {:noreply, state}

  defp here do
    case System.get_env("REX_BLOCK") do
      pane when pane in [nil, ""] -> []
      pane -> [request(%{pane: pane})]
    end
  end
end
