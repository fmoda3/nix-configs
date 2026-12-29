defmodule Chi.Ext.ChiStatusDashboard do
  @moduledoc """
  Collects what the status dashboard shows and chi's own state does not have: the time, Git, and how much of a subscription is used. `chi-status-dashboard.tui.ex` draws the footer.

  Git and the provider are asked only while the dashboard is on and a terminal is there to show it.
  """

  use Chi.Extension, api: "1.0"

  alias Chi.{Job, Session}
  alias __MODULE__.{Quota, Repo}

  @repo_ms 10_000
  @limits_ms 60_000

  @impl Chi.Extension
  def init(ctx) do
    state = %{
      on?: true,
      terminal?: terminal?(Session.clients(ctx)),
      started_ms: now(),
      agent_since_ms: nil,
      agent_ms: 0
    }

    {:ok, state,
     [
       command("status-dashboard", "Toggle the status dashboard (/status-dashboard [on|off])",
         run: &switch/3,
         argument_hint: "[on|off]",
         complete: fn _typed, _job -> ["on", "off"] end
       ),
       on(:clients_change, &clients_change/3),
       on(:agent_start, &agent_start/3),
       on(:agent_end, &agent_end/3),
       on(:tool_execution_end, &tool_end/3),
       on(:model_select, &model_select/3),
       on(:after_provider_response, &answered/3),
       timer(@repo_ms, :repo),
       timer(@limits_ms, :limits),
       publish("on", true),
       runtime(state)
     ] ++ repo(state) ++ limits(state)}
  end

  # -- on and off ---------------------------------------------------------------------

  @doc false
  def switch(args, _ctx, state) do
    case String.downcase(String.trim(args)) do
      arg when arg in ["", "on", "off"] ->
        on? = arg == "on" or (arg == "" and not state.on?)
        state = %{state | on?: on?}
        said = notify("Status dashboard #{if on?, do: "enabled", else: "disabled"}")
        {:noreply, state, [publish("on", on?), said] ++ repo(state) ++ limits(state)}

      _ ->
        {:noreply, state, [notify("Usage: /status-dashboard [on|off]", level: :warning)]}
    end
  end

  @doc false
  def clients_change(%{clients: clients}, _ctx, %{terminal?: before} = state) do
    state = %{state | terminal?: terminal?(clients)}
    {:noreply, state, if(before, do: [], else: repo(state) ++ limits(state))}
  end

  defp terminal?(clients), do: Enum.any?(clients, & &1.part?)

  # -- time ---------------------------------------------------------------------------

  @doc false
  def agent_start(_event, _ctx, state) do
    state = %{state | agent_since_ms: now()}
    {:noreply, state, [runtime(state)]}
  end

  @doc false
  def agent_end(_event, _ctx, state) do
    worked = if state.agent_since_ms, do: max(now() - state.agent_since_ms, 0), else: 0
    state = %{state | agent_since_ms: nil, agent_ms: state.agent_ms + worked}
    {:noreply, state, [runtime(state) | repo(state)]}
  end

  defp runtime(state),
    do: publish("runtime", Map.take(state, [:started_ms, :agent_since_ms, :agent_ms]))

  defp now, do: System.system_time(:millisecond)

  # -- Git and the provider -------------------------------------------------------------

  @impl Chi.Extension
  def handle_info(:repo, _ctx, state),
    do: {:noreply, state, [timer(@repo_ms, :repo) | repo(state)]}

  def handle_info(:limits, _ctx, state),
    do: {:noreply, state, [timer(@limits_ms, :limits) | limits(state)]}

  @doc false
  def tool_end(%{tool_name: tool}, _ctx, state) when tool in ["edit", "write"],
    do: {:noreply, state, repo(state)}

  def tool_end(_event, _ctx, state), do: {:noreply, state}

  @doc false
  def model_select(%{model: %{provider: same}, previous_model: %{provider: same}}, _ctx, state),
    do: {:noreply, state}

  def model_select(_another_provider, _ctx, state), do: {:noreply, state, limits(state)}

  defp repo(%{on?: true, terminal?: true}),
    do: [job(&[publish("repo", Repo.load(&1))], key: "repo")]

  defp repo(_unseen), do: []

  defp limits(%{on?: true, terminal?: true}), do: [job(&ask_limits/1, key: "limits")]
  defp limits(_unseen), do: []

  defp ask_limits(job) do
    with %{provider: provider} <- Job.ctx(job).model,
         {:ok, windows} <- Quota.ask(job, provider) do
      [publish("limits." <> provider, windows)]
    else
      _nothing_new -> []
    end
  end

  # Anthropic says it with each answer, too: newer than what was asked for last.
  @doc false
  def answered(%{headers: headers}, _ctx, state) do
    case Quota.headers(headers) do
      [] -> {:noreply, state}
      windows -> {:noreply, state, [publish("limits.anthropic", windows)]}
    end
  end
end

defmodule Chi.Ext.ChiStatusDashboard.Repo do
  @moduledoc false
  alias Chi.Job

  def load(job) do
    with {:ok, paths} <-
           git(
             job,
             ~w(rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel)
           ),
         [git_dir, common_dir, root] <- String.split(paths, "\n", trim: true) do
      branch =
        case git(job, ~w(symbolic-ref --quiet --short HEAD)) do
          {:ok, branch} -> String.trim(branch)
          :error -> "detached"
        end

      # A background diff must not refresh the index or acquire index.lock.
      diff =
        case git(
               job,
               ~w(-c diff.autoRefreshIndex=false diff --no-ext-diff --no-textconv --numstat HEAD --)
             ) do
          {:ok, output} -> output |> numstat() |> Tuple.to_list()
          :error -> nil
        end

      %{branch: branch, worktree: if(git_dir != common_dir, do: Path.basename(root)), diff: diff}
    else
      _ -> %{git: false}
    end
  end

  defp git(job, args) do
    case Job.exec(job, "git", args, timeout_ms: 2500, max_bytes: 1_048_576) do
      {:ok, %{code: 0, stdout: output}} -> {:ok, output}
      _ -> :error
    end
  end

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

defmodule Chi.Ext.ChiStatusDashboard.Quota do
  @moduledoc "The windows of a subscription: `%{label:, used:, reset:}`, `used` in percent, `reset` in Unix seconds or `nil`."

  alias Chi.Job

  @pages %{
    "anthropic" => "/api/oauth/usage",
    "openai-codex" => "/backend-api/wham/usage"
  }

  # `:error`: it is not known, and what was known may still be right.
  def ask(job, provider) when is_map_key(@pages, provider) do
    case Job.provider_request(job, provider, @pages[provider], timeout_ms: 5000) do
      {:ok, %{status: 200, body: body}} -> {:ok, windows(provider, body)}
      {:error, :no_sign_in} -> {:ok, []}
      _failed -> :error
    end
  end

  def ask(_job, _another_provider), do: :error

  def windows("anthropic", %{} = body) do
    for {key, label} <- [{"five_hour", "5h"}, {"seven_day", "7d"}],
        %{"utilization" => used} = window when is_number(used) <- [body[key]],
        do: %{label: label, used: used, reset: unix(window["resets_at"])}
  end

  def windows("openai-codex", %{"rate_limit" => %{} = limits}) do
    for {key, fallback} <- [{"primary_window", "5h"}, {"secondary_window", "7d"}],
        %{"used_percent" => used} = window when is_number(used) <- [limits[key]],
        do: %{
          label: label(window["limit_window_seconds"], fallback),
          used: used,
          reset: number(window["reset_at"])
        }
  end

  def windows(_provider, _page_has_changed), do: []

  # (`used` is a share of 1 there)
  def headers(headers) do
    for label <- ["5h", "7d"],
        name = "anthropic-ratelimit-unified-#{label}-",
        {used, ""} <- [Float.parse(headers[name <> "utilization"] || "")] do
      reset =
        case Integer.parse(headers[name <> "reset"] || "") do
          {seconds, _rest} -> seconds
          :error -> nil
        end

      %{label: label, used: used * 100, reset: reset}
    end
  end

  defp label(seconds, _) when is_number(seconds) and seconds >= 86_400,
    do: "#{round(seconds / 86_400)}d"

  defp label(seconds, _) when is_number(seconds) and seconds >= 3600,
    do: "#{round(seconds / 3600)}h"

  defp label(_, fallback), do: fallback

  defp unix(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, date, _offset} -> DateTime.to_unix(date)
      _ -> nil
    end
  end

  defp unix(_), do: nil

  defp number(number) when is_number(number), do: number
  defp number(_), do: nil
end
