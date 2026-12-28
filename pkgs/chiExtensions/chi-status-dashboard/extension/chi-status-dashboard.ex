defmodule Chi.Ext.ChiStatusDashboard.Footer do
  @moduledoc false
  @behaviour Chi.TUI.Core.Component

  alias Chi.TUI.Core.{Text, Width}

  # Keep the dashboard's colors in sync with pi-status-dashboard's theme.ts.
  @frappe %{
    flamingo: "238;190;190",
    mauve: "202;158;230",
    red: "231;130;132",
    peach: "239;159;118",
    yellow: "229;200;144",
    green: "166;209;137",
    sky: "153;209;219",
    sapphire: "133;193;220",
    blue: "140;170;238",
    lavender: "186;187;241",
    text: "198;208;245",
    subtext0: "165;173;206"
  }

  defstruct model: "n/a",
            thinking: :off,
            usage: nil,
            context: nil,
            repo: :loading,
            limits: [],
            active: false,
            session_ms: 0,
            agent_ms: 0,
            unix_seconds: 0

  @impl Chi.TUI.Core.Component
  def render(footer, width, context) do
    data = Map.get(context.assigns, :footer_data, %{})
    lines = layout(panels(footer, data), width)
    {lines, footer}
  end

  defp panels(footer, data) do
    usage = footer.usage
    totals = usage.totals

    tokens =
      "↑#{count(totals.input)} ↓#{count(totals.output)} R#{count(totals.cache_read)} W#{count(totals.cache_write)}"

    hit = if usage.cache_hit, do: fixed(usage.cache_hit, 1) <> "%", else: "n/a"

    cost =
      paint(:green, "$" <> fixed(totals.cost.total, 2)) <>
        " " <> paint(:subtext0, "•") <> " " <> paint(:mauve, "CH " <> hit)

    activity = if footer.active, do: "● ", else: ""

    panels = [
      {"MODEL", "",
       rows([
         {"model", paint(:blue, clean(footer.model))},
         {"thinking", paint(:sky, to_string(footer.thinking))}
       ])},
      {"USAGE", paint(:lavender, tokens),
       rows([{"cost", cost}, {"context", context_usage(footer.context)}])},
      {"RUNTIME", "",
       rows([
         {"session", paint(:yellow, duration(footer.session_ms))},
         {"agent", paint(:yellow, activity <> duration(footer.agent_ms))}
       ])}
    ]

    windows = Enum.take(footer.limits, 2)

    percent_width =
      windows
      |> Enum.map(fn {_, percent, _} -> String.length(percent_label(percent)) end)
      |> Enum.max(fn -> 0 end)

    limits =
      for {label, percent, reset} <- windows do
        {label,
         meter(percent, percent_width) <> paint(:text, reset_in(reset, footer.unix_seconds))}
      end

    quotas = if limits == [], do: [], else: [{"RATE LIMITS", "", rows(limits)}]

    statuses =
      data
      |> Map.get(:statuses, [])
      |> Enum.map(fn {_key, text} -> text |> clean() |> String.trim() end)
      |> Enum.reject(&(&1 == ""))
      |> Enum.map(&paint(:text, &1))
      |> Enum.chunk_every(2)
      |> Enum.map(&{"EXTENSIONS", "", &1})

    panels ++ quotas ++ [git_panel(footer.repo, data)] ++ statuses
  end

  defp git_panel(:loading, data),
    do: {"GIT", "", rows([{"branch", paint(:flamingo, clean(data[:branch] || "…"))}])}

  defp git_panel(:no_git, _data), do: {"GIT", "", [paint(:text, "not a git worktree")]}

  defp git_panel(repo, _data) do
    diff =
      case repo.diff do
        {adds, removes} ->
          paint(:green, "+#{adds}") <> " " <> paint(:red, "-#{removes}")

        nil ->
          ""
      end

    {"GIT", diff,
     rows([
       {"branch", paint(:flamingo, clean(repo.branch))},
       {"worktree", paint(:flamingo, clean(repo.worktree || "n/a"))}
     ])}
  end

  defp rows(rows) do
    label_width = rows |> Enum.map(fn {label, _} -> Width.visible_width(label) end) |> Enum.max()

    for {label, value} <- rows do
      paint(:subtext0, fit(label, label_width) <> " │ ") <> value
    end
  end

  defp layout(_panels, width) when width <= 0, do: []

  defp layout(panels, width) when width < 8 do
    for {title, _, _} <- panels, do: Text.truncate(paint(:sapphire, title), width, "")
  end

  defp layout(panels, width) do
    panels
    |> Enum.map(&box(&1, width))
    |> Enum.chunk_while(
      {[], 0},
      fn {lines, columns}, {row, used} ->
        cond do
          row == [] -> {:cont, {[lines], columns}}
          used + 1 + columns <= width -> {:cont, {[lines | row], used + 1 + columns}}
          true -> {:cont, join_row(row), {[lines], columns}}
        end
      end,
      fn
        {[], 0} -> {:cont, []}
        {row, _} -> {:cont, join_row(row), []}
      end
    )
    |> List.flatten()
  end

  defp box({title, detail, rows}, width) do
    title = paint(:sapphire, " #{title} ")
    detail = if detail == "", do: "", else: " " <> detail <> " "

    header_width =
      Width.visible_width(title) + Width.visible_width(detail) + if(detail == "", do: 0, else: 1)

    wanted = Enum.max([18, header_width + 2 | Enum.map(rows, &(Width.visible_width(&1) + 4))])
    columns = min(width, wanted)
    border = &paint(:subtext0, &1)
    top = border.("╭") <> top_border(title, detail, columns - 2, border) <> border.("╮")

    middle =
      for row <- Enum.take(rows ++ [""], 2),
          do: border.("│ ") <> fit(row, columns - 4) <> border.(" │")

    bottom = border.("╰" <> String.duplicate("─", columns - 2) <> "╯")
    {[top | middle] ++ [bottom], columns}
  end

  defp top_border(title, detail, width, border) do
    remaining = width - Width.visible_width(title) - Width.visible_width(detail)

    if detail != "" and remaining >= 1 do
      title <> border.(String.duplicate("─", remaining)) <> detail
    else
      text = Text.truncate(title <> detail, width, "…")
      text <> border.(String.duplicate("─", width - Width.visible_width(text)))
    end
  end

  defp join_row(row) do
    row |> Enum.reverse() |> Enum.zip_with(&Enum.join(&1, " "))
  end

  defp fit(text, width), do: Text.truncate(text, width, "…", true)

  defp context_usage(%{tokens: tokens, context_window: window, percent: percent})
       when is_number(tokens) and is_number(percent) do
    meter(percent) <> " " <> paint(:text, "#{count(tokens)}/#{count(window)}")
  end

  defp context_usage(_), do: paint(:text, "n/a")

  defp percent_label(percent), do: "#{round(percent)}%"

  defp meter(percent, width \\ 0) do
    used = round(min(100, max(0, percent)) / 20)
    bar = String.duplicate("█", used) <> String.duplicate("░", 5 - used)

    color =
      cond do
        percent >= 90 -> :red
        percent >= 75 -> :peach
        percent >= 50 -> :yellow
        true -> :green
      end

    label = String.pad_leading(percent_label(percent), width)
    paint(color, "#{label} #{bar}")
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
  defp paint(_color, ""), do: ""
  defp paint(color, text), do: "\e[38;2;#{Map.fetch!(@frappe, color)}m#{text}\e[39m"

  defp clean(text) do
    if String.valid?(text),
      do: Regex.replace(~r/[\p{Cc}\p{Zl}\p{Zp}]/u, Width.strip_ansi(text), " "),
      else: "?"
  end
end

defmodule Chi.Ext.ChiStatusDashboard do
  @moduledoc "A live status dashboard in Chi's interactive footer."
  @behaviour Chi.Extension

  alias Chi.Extension.{API, Context, Event, UI}
  alias __MODULE__.{Data, Footer, RateLimits, Repo}

  @impl Chi.Extension
  def init(api) do
    API.register_command(api, "status-dashboard",
      description: "Toggle the status dashboard (/status-dashboard [on|off])",
      handler: &command/3
    )

    API.on(api, :session_start, fn _, ctx, state ->
      update(ctx, %{state | session_start: now()})
    end)

    API.on(api, :session_shutdown, fn _, ctx, state ->
      {:noreply, stop(ctx, state)}
    end)

    API.on(api, :agent_start, fn _, ctx, state ->
      update(ctx, %{state | agent_start: now()})
    end)

    API.on(api, :agent_end, fn _, ctx, state ->
      update(ctx, %{
        state
        | agent_ms: state.agent_ms + elapsed(state.agent_start, now()),
          agent_start: nil,
          next_repo: nil
      })
    end)

    API.on(api, :tool_execution_end, fn
      %{tool_name: tool}, _, %{ctx: %Context{}} = state when tool in ["edit", "write"] ->
        {:noreply, refresh_jobs(%{state | next_repo: nil}, now())}

      _, _, state ->
        {:noreply, state}
    end)

    for event <- [
          :turn_end,
          :session_compact,
          :session_tree,
          :model_select,
          :thinking_level_select
        ] do
      API.on(api, event, fn event, ctx, state -> update(ctx, state, event) end)
    end

    {:ok,
     %{
       enabled: true,
       ctx: nil,
       timer: nil,
       jobs: %{},
       session_start: nil,
       agent_start: nil,
       agent_ms: 0,
       next_repo: nil,
       next_limits: nil,
       provider: nil,
       model: nil,
       footer: %Footer{}
     }}
  end

  defp command(args, %{mode: :interactive} = ctx, state) do
    case String.downcase(String.trim(args)) do
      arg when arg in ["", "on", "off"] ->
        enabled = arg == "on" or (arg == "" and not state.enabled)
        state = %{state | enabled: enabled}

        {:noreply, state} = if enabled, do: update(ctx, state), else: {:noreply, stop(ctx, state)}
        UI.notify(ctx, "Status dashboard #{if enabled, do: "enabled", else: "disabled"}", :info)
        {:noreply, state}

      _ ->
        UI.notify(ctx, "Usage: /status-dashboard [on|off]", :warning)
        {:noreply, state}
    end
  end

  defp command(_args, _ctx, state), do: {:noreply, state}

  defp update(ctx, state, event \\ nil)

  defp update(%{mode: :interactive, has_ui: true} = ctx, %{enabled: true} = state, event) do
    model = if match?(%Event.ModelSelect{}, event), do: event.model, else: Context.model(ctx)

    thinking =
      if match?(%Event.ThinkingLevelSelect{}, event),
        do: event.level,
        else: Context.thinking_level(ctx)

    provider = RateLimits.provider(model)

    state =
      if provider != state.provider do
        %{state | provider: provider, next_limits: nil, footer: %{state.footer | limits: []}}
      else
        state
      end

    footer = %{
      state.footer
      | model: if(model, do: model.name || model.id, else: "n/a"),
        thinking: thinking,
        usage: Data.usage(Context.entries(ctx)),
        context: Context.context_usage(ctx)
    }

    state = %{state | ctx: ctx, model: model, footer: footer}
    {:noreply, state |> refresh_jobs(now()) |> publish() |> schedule_tick()}
  end

  defp update(_ctx, state, _event), do: {:noreply, state}

  @impl Chi.Extension
  def handle_info({:timeout, timer, :dashboard_tick}, %{timer: timer} = state) do
    {:noreply, %{state | timer: nil} |> refresh_jobs(now()) |> publish() |> schedule_tick()}
  end

  def handle_info({:dashboard_result, kind, pid, result}, state) do
    case state.jobs do
      %{^kind => {^pid, monitor}} ->
        Process.demonitor(monitor, [:flush])
        state = %{state | jobs: Map.delete(state.jobs, kind)}

        footer =
          case {kind, result} do
            {:repo, repo} ->
              %{state.footer | repo: repo}

            {:limits, {provider, {:ok, limits}}} when provider == state.provider ->
              %{state.footer | limits: limits}

            _ ->
              state.footer
          end

        {:noreply, publish(%{state | footer: footer})}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, monitor, :process, _pid, _reason}, state) do
    jobs = Map.reject(state.jobs, fn {_, {_, ref}} -> ref == monitor end)
    {:noreply, %{state | jobs: jobs}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp refresh_jobs(%{ctx: ctx} = state, at) do
    state =
      if due?(state, :repo, state.next_repo, at) do
        state
        |> start_job(:repo, fn -> Repo.load(ctx) end)
        |> Map.put(:next_repo, at + 10_000)
      else
        state
      end

    if state.provider && due?(state, :limits, state.next_limits, at) do
      provider = state.provider
      model = state.model
      registry = Context.model_registry(ctx)

      state
      |> start_job(:limits, fn -> {provider, RateLimits.fetch(provider, model, registry)} end)
      |> Map.put(:next_limits, at + 60_000)
    else
      state
    end
  end

  defp due?(state, kind, next, at),
    do: not Map.has_key?(state.jobs, kind) and (is_nil(next) or next <= at)

  defp start_job(state, kind, work) do
    owner = self()
    job = spawn_monitor(fn -> send(owner, {:dashboard_result, kind, self(), work.()}) end)
    %{state | jobs: Map.put(state.jobs, kind, job)}
  end

  defp cancel_job(state, kind) do
    case Map.pop(state.jobs, kind) do
      {nil, _} ->
        state

      {{pid, monitor}, jobs} ->
        Process.demonitor(monitor, [:flush])
        Process.exit(pid, :kill)
        %{state | jobs: jobs}
    end
  end

  defp publish(%{ctx: nil} = state), do: state

  defp publish(state) do
    at = now()

    UI.set_footer(state.ctx, %{
      state.footer
      | session_ms: elapsed(state.session_start, at),
        agent_ms: state.agent_ms + elapsed(state.agent_start, at),
        active: state.agent_start != nil,
        unix_seconds: System.system_time(:second)
    })

    state
  end

  defp stop(ctx, state) do
    if state.ctx, do: UI.set_footer(ctx, nil)
    if state.timer, do: Process.cancel_timer(state.timer)
    # Let an in-flight quota read finish: Chi may be refreshing OAuth under
    # the auth-store lock. Ignore its UI update while disabled or shutting down.
    state = cancel_job(state, :repo)
    %{state | ctx: nil, timer: nil, next_repo: nil, next_limits: nil}
  end

  defp schedule_tick(%{timer: nil} = state),
    do: %{state | timer: :erlang.start_timer(1000, self(), :dashboard_tick)}

  defp schedule_tick(state), do: state
  defp elapsed(nil, _at), do: 0
  defp elapsed(start, at), do: max(0, at - start)
  defp now, do: System.monotonic_time(:millisecond)
end

defmodule Chi.Ext.ChiStatusDashboard.Data do
  @moduledoc false
  alias Chi.AI.Types.{AssistantMessage, ToolResultMessage, Usage}
  alias Chi.Coding.Types.SessionEntry

  def usage(entries) do
    Enum.reduce(entries, %{totals: Usage.zero(), cache_hit: nil}, fn entry, acc ->
      case entry do
        %SessionEntry.Message{message: %AssistantMessage{usage: %Usage{} = usage}} ->
          prompt = usage.input + usage.cache_read + usage.cache_write
          hit = if prompt > 0, do: 100 * usage.cache_read / prompt
          %{totals: Usage.combine(acc.totals, usage), cache_hit: hit}

        %SessionEntry.Message{message: %ToolResultMessage{usage: usage}} ->
          add(acc, usage)

        %type{usage: usage}
        when type in [SessionEntry.Usage, SessionEntry.Compaction, SessionEntry.BranchSummary] ->
          add(acc, usage)

        _ ->
          acc
      end
    end)
  end

  defp add(acc, %Usage{} = usage), do: %{acc | totals: Usage.combine(acc.totals, usage)}
  defp add(acc, _), do: acc

  def numstat(output) do
    output
    |> String.split("\n", trim: true)
    |> Enum.reduce({0, 0}, fn line, {adds, removes} ->
      case String.split(line, "\t", parts: 3) do
        [a, r, _path] -> {adds + count(a), removes + count(r)}
        _ -> {adds, removes}
      end
    end)
  end

  defp count(field) do
    case Integer.parse(field) do
      {number, ""} when number >= 0 -> number
      _ -> 0
    end
  end
end

defmodule Chi.Ext.ChiStatusDashboard.Repo do
  @moduledoc false
  alias Chi.Extension.API
  alias Chi.Ext.ChiStatusDashboard.Data

  def load(ctx) do
    with {:ok, paths} <-
           git(
             ctx,
             ~w(rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel)
           ),
         [git_dir, common_dir, root] <- String.split(paths, "\n", trim: true) do
      branch =
        case git(ctx, ~w(symbolic-ref --quiet --short HEAD)) do
          {:ok, branch} -> String.trim(branch)
          :error -> "detached"
        end

      # A background diff must not refresh the index or acquire index.lock.
      diff =
        case git(
               ctx,
               ~w(-c diff.autoRefreshIndex=false diff --no-ext-diff --no-textconv --numstat HEAD --)
             ) do
          {:ok, output} -> Data.numstat(output)
          :error -> nil
        end

      %{branch: branch, worktree: if(git_dir != common_dir, do: Path.basename(root)), diff: diff}
    else
      _ -> :no_git
    end
  end

  defp git(ctx, args) do
    case API.exec(ctx.api, "git", args, cwd: ctx.cwd, timeout: 2500, max_buffer: 1_048_576) do
      %{code: 0, stdout: output} -> {:ok, output}
      _ -> :error
    end
  end
end

defmodule Chi.Ext.ChiStatusDashboard.RateLimits do
  @moduledoc false
  alias Chi.AI.Core.OpenAI.Codex
  alias Chi.AI.ModelRegistry

  def provider(%{provider: "openai-codex"}), do: :codex
  def provider(%{provider: "anthropic"}), do: :anthropic
  def provider(_), do: nil

  # Only send Chi-managed OAuth credentials and only to the matching provider.
  # Never send a configured API key or follow redirects with these credentials.
  def fetch(_provider, _model, nil), do: {:ok, []}

  def fetch(provider, model, registry) do
    with {:ok, %{api_key: token, source: "OAuth"}} <- ModelRegistry.auth(registry, model),
         {:ok, url, headers} <- endpoint(provider, token) do
      case Req.get(url,
             auth: {:bearer, token},
             headers: headers,
             retry: false,
             redirect: false,
             receive_timeout: 5_000,
             connect_options: [timeout: 3_000]
           ) do
        {:ok, %{status: 200, body: body}} when is_map(body) -> {:ok, windows(provider, body)}
        _ -> :error
      end
    else
      {:error, _} -> :error
      _ -> {:ok, []}
    end
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  defp endpoint(:anthropic, _token) do
    {:ok, "https://api.anthropic.com/api/oauth/usage",
     [{"anthropic-beta", "oauth-2025-04-20"}, {"accept", "application/json"}]}
  end

  defp endpoint(:codex, token) do
    with {:ok, account} <- Codex.account_id(token) do
      {:ok, "https://chatgpt.com/backend-api/wham/usage",
       [{"chatgpt-account-id", account}, {"accept", "application/json"}]}
    end
  end

  def windows(:anthropic, body) do
    for {key, label} <- [{"five_hour", "5h"}, {"seven_day", "7d"}],
        %{"utilization" => used} = window <- [body[key]],
        is_number(used) do
      {label, used, iso_timestamp(window["resets_at"])}
    end
  end

  def windows(:codex, %{"rate_limit" => limits}) when is_map(limits) do
    for {key, fallback} <- [{"primary_window", "5h"}, {"secondary_window", "7d"}],
        %{"used_percent" => used} = window <- [limits[key]],
        is_number(used) do
      {codex_label(window["limit_window_seconds"], fallback), used, window["reset_at"]}
    end
  end

  def windows(_, _), do: []

  defp codex_label(seconds, _) when is_number(seconds) and seconds >= 86_400,
    do: "#{round(seconds / 86_400)}d"

  defp codex_label(seconds, _) when is_number(seconds) and seconds >= 3600,
    do: "#{round(seconds / 3600)}h"

  defp codex_label(_, fallback), do: fallback

  defp iso_timestamp(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, date, _offset} -> DateTime.to_unix(date)
      _ -> nil
    end
  end

  defp iso_timestamp(_), do: nil
end
