defmodule Chi.Ext.ChiStatusDashboard.TUI do
  @moduledoc "The status dashboard: a footer of boxes. `/status-dashboard off` brings chi's own back."

  use Chi.TUI.Extension, api: "1.0"

  # The palette of pi-status-dashboard's theme.ts (Catppuccin Frappé), whatever the user's theme is.
  @frappe %{
    flamingo: {:rgb, 238, 190, 190},
    mauve: {:rgb, 202, 158, 230},
    red: {:rgb, 231, 130, 132},
    peach: {:rgb, 239, 159, 118},
    yellow: {:rgb, 229, 200, 144},
    green: {:rgb, 166, 209, 137},
    sky: {:rgb, 153, 209, 219},
    sapphire: {:rgb, 133, 193, 220},
    blue: {:rgb, 140, 170, 238},
    lavender: {:rgb, 186, 187, 241},
    text: {:rgb, 198, 208, 245},
    subtext0: {:rgb, 165, 173, 206}
  }

  # How long a window that has begun anew still shows its old number, until there is another one.
  @old_window_s 60

  # The state is the time, as of the last second.
  @impl Chi.TUI.Extension
  def init(_ctx), do: {:ok, now(), [footer(&dashboard/2), timer(1000, :tick)]}

  # (another state draws again)
  @impl Chi.TUI.Extension
  def handle_info(:tick, %{shared: %{"on" => false}}, state),
    do: {:noreply, state, [timer(1000, :tick)]}

  def handle_info(:tick, _ctx, _state), do: {:noreply, now(), [timer(1000, :tick)]}

  defp now, do: System.system_time(:millisecond)

  # -- the boxes ----------------------------------------------------------------------

  @doc false
  def dashboard(%{shared: %{"on" => false}}, _width), do: nil
  def dashboard(view, width), do: layout(boxes(view), &paint(view.theme, &1, &2), width)

  # `{title, detail, rows}`, with their colors.
  defp boxes(%{session: session, shared: shared, state: now} = view) do
    paint = &paint(view.theme, &1, &2)
    usage = session.usage || %{input: 0, output: 0, cache_read: 0, cache_write: 0, cost: 0}

    [model(session, paint), usage(usage, paint)] ++
      [runtime(shared["runtime"], now, paint)] ++
      limits(shared["limits.#{session.model && session.model.provider}"], div(now, 1000), paint) ++
      [git(shared["repo"], session.git_branch, paint)] ++ statuses(session.statuses, paint)
  end

  defp model(session, paint) do
    name = if session.model, do: session.model.name || session.model.id, else: "n/a"

    {"MODEL", "",
     rows(
       [
         {"model", paint.(:blue, clean(name))},
         {"thinking", paint.(:sky, to_string(session.thinking_level))}
       ],
       paint
     )}
  end

  defp usage(usage, paint) do
    tokens =
      "↑#{count(usage.input)} ↓#{count(usage.output)} R#{count(usage.cache_read)} W#{count(usage.cache_write)}"

    hit = usage[:cache_hit_rate]
    hit = if hit, do: fixed(hit, 1) <> "%", else: "n/a"

    cost =
      paint.(:green, "$" <> fixed(usage.cost, 2)) <>
        " " <> paint.(:subtext0, "•") <> " " <> paint.(:mauve, "CH " <> hit)

    {"USAGE", paint.(:lavender, tokens),
     rows([{"cost", cost}, {"context", context(usage[:context], paint)}], paint)}
  end

  defp context(%{tokens: tokens, window: window, percent: percent}, paint)
       when is_number(tokens) and is_number(percent),
       do: meter(percent, 0, paint) <> " " <> paint.(:text, "#{count(tokens)}/#{count(window)}")

  defp context(_, paint), do: paint.(:text, "n/a")

  defp runtime(runtime, now, paint) do
    %{"started_ms" => started, "agent_since_ms" => since, "agent_ms" => worked} =
      runtime || %{"started_ms" => now, "agent_since_ms" => nil, "agent_ms" => 0}

    agent = if since, do: "● " <> duration(worked + max(now - since, 0)), else: duration(worked)

    {"RUNTIME", "",
     rows(
       [
         {"session", paint.(:yellow, duration(max(now - started, 0)))},
         {"agent", paint.(:yellow, agent)}
       ],
       paint
     )}
  end

  defp limits(nil, _now, _paint), do: []

  defp limits(windows, now, paint) do
    windows =
      windows
      |> Enum.reject(&(is_number(&1["reset"]) and &1["reset"] + @old_window_s < now))
      |> Enum.take(2)

    width = windows |> Enum.map(&String.length(percent(&1["used"]))) |> Enum.max(fn -> 0 end)

    rows =
      for %{"label" => label, "used" => used, "reset" => reset} <- windows,
          do: {label, meter(used, width, paint) <> paint.(:text, reset_in(reset, now))}

    if rows == [], do: [], else: [{"RATE LIMITS", "", rows(rows, paint)}]
  end

  defp git(nil, branch, paint),
    do: {"GIT", "", rows([{"branch", paint.(:flamingo, clean(branch || "…"))}], paint)}

  defp git(%{"git" => false}, _branch, paint),
    do: {"GIT", "", [paint.(:text, "not a git worktree")]}

  defp git(repo, _branch, paint) do
    diff =
      case repo["diff"] do
        [adds, removes] -> paint.(:green, "+#{adds}") <> " " <> paint.(:red, "-#{removes}")
        nil -> ""
      end

    {"GIT", diff,
     rows(
       [
         {"branch", paint.(:flamingo, clean(repo["branch"]))},
         {"worktree", paint.(:flamingo, clean(repo["worktree"] || "n/a"))}
       ],
       paint
     )}
  end

  defp statuses(statuses, paint) do
    statuses
    |> Enum.sort()
    |> Enum.map(fn {_key, text} -> text |> clean() |> String.trim() end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&paint.(:text, &1))
    |> Enum.chunk_every(2)
    |> Enum.map(&{"EXTENSIONS", "", &1})
  end

  defp rows(rows, paint) do
    label_width = rows |> Enum.map(fn {label, _} -> Line.width(label) end) |> Enum.max()

    for {label, value} <- rows,
        do: paint.(:subtext0, Line.fill(label, label_width) <> " │ ") <> value
  end

  # -- their places -------------------------------------------------------------------

  defp layout(boxes, paint, width) when width < 8,
    do: for({title, _, _} <- boxes, do: Line.cut(paint.(:sapphire, title), width, ""))

  # As many beside each other as there is room for.
  defp layout(boxes, paint, width) do
    boxes
    |> Enum.map(&box(&1, paint, width))
    |> Enum.chunk_while(
      {[], 0},
      fn {lines, columns}, {row, used} ->
        cond do
          row == [] -> {:cont, {[lines], columns}}
          used + 1 + columns <= width -> {:cont, {[lines | row], used + 1 + columns}}
          true -> {:cont, beside(row), {[lines], columns}}
        end
      end,
      fn {row, _} -> {:cont, beside(row), []} end
    )
    |> List.flatten()
  end

  defp beside(row), do: row |> Enum.reverse() |> Enum.zip_with(&Enum.join(&1, " "))

  defp box({title, detail, rows}, paint, width) do
    title = paint.(:sapphire, " #{title} ")
    detail = if detail == "", do: "", else: " " <> detail <> " "

    header_width = Line.width(title) + Line.width(detail) + if(detail == "", do: 0, else: 1)
    wanted = Enum.max([18, header_width + 2 | Enum.map(rows, &(Line.width(&1) + 4))])
    columns = min(width, wanted)
    border = &paint.(:subtext0, &1)
    top = border.("╭") <> top_border(title, detail, columns - 2, border) <> border.("╮")

    middle =
      for row <- Enum.take(rows ++ [""], 2),
          do: border.("│ ") <> Line.fill(row, columns - 4) <> border.(" │")

    bottom = border.("╰" <> String.duplicate("─", columns - 2) <> "╯")
    {[top | middle] ++ [bottom], columns}
  end

  defp top_border(title, detail, width, border) do
    remaining = width - Line.width(title) - Line.width(detail)

    if detail != "" and remaining >= 1 do
      title <> border.(String.duplicate("─", remaining)) <> detail
    else
      text = Line.cut(title <> detail, width)
      text <> border.(String.duplicate("─", width - Line.width(text)))
    end
  end

  # -- words --------------------------------------------------------------------------

  defp percent(percent), do: "#{round(percent)}%"

  defp meter(percent, width, paint) do
    used = round(min(100, max(0, percent)) / 20)
    bar = String.duplicate("█", used) <> String.duplicate("░", 5 - used)

    color =
      cond do
        percent >= 90 -> :red
        percent >= 75 -> :peach
        percent >= 50 -> :yellow
        true -> :green
      end

    paint.(color, "#{String.pad_leading(percent(percent), width)} #{bar}")
  end

  defp reset_in(at, now) when is_number(at) and at > now,
    do: " • " <> duration(round(at - now) * 1000)

  defp reset_in(at, _now) when is_number(at), do: " • now"
  defp reset_in(_, _), do: ""

  defp duration(ms) do
    seconds = div(ms, 1000)
    hours = div(seconds, 3600)
    minutes = rem(div(seconds, 60), 60)
    rest = rem(seconds, 60)

    cond do
      hours >= 24 -> "#{div(hours, 24)}d #{rem(hours, 24)}h"
      hours > 0 -> "#{hours}h #{minutes}m #{rest}s"
      minutes > 0 -> "#{minutes}m #{rest}s"
      true -> "#{rest}s"
    end
  end

  defp count(n) when n < 1000, do: Integer.to_string(round(n))
  defp count(n) when n < 10_000, do: fixed(n / 1000, 1) <> "k"
  defp count(n) when n < 1_000_000, do: "#{round(n / 1000)}k"
  defp count(n), do: fixed(n / 1_000_000, 2) <> "M"

  defp fixed(n, digits), do: :erlang.float_to_binary(n * 1.0, decimals: digits)

  defp paint(_theme, _color, ""), do: ""
  defp paint(theme, color, text), do: Theme.fg(theme, Map.fetch!(@frappe, color), text)

  # Of somebody else's text what can stand in a line: no escape sequences, no control characters.
  @escapes ~r/\e(?:\[[0-?]*[ -\/]*[@-~]|\][^\a\e]*(?:\a|\e\\)|.)/u
  defp clean(text) do
    if String.valid?(text),
      do: Regex.replace(~r/[\p{Cc}\p{Zl}\p{Zp}]/u, Regex.replace(@escapes, text, ""), " "),
      else: "?"
  end
end
