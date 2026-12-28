defmodule Chi.Ext.ChiRex do
  @moduledoc "Rex session context, pane labels, and visible command runners."
  @behaviour Chi.Extension

  alias Chi.AI.Boundaries.Json
  alias Chi.Agent.Tool
  alias Chi.Agent.Types.ToolResult
  alias Chi.Extension.{API, Context, UI}

  @directions ~w(below right left above)
  @tools ~w(set_session_name run_in_pane check_pane)
  @naming if("@sessionNaming@" == "false", do: "false", else: "true")
  @diff ~S(if jj root >/dev/null 2>&1; then exec jj --no-pager diff "$@"; else exec git --no-pager diff "$@"; fi)
  @runner ~S"""
  trap : INT
  status() {
    msg=$(printf %s "$2" | tr '\n\t' '  ' | cut -c1-200 | base64 | tr -d '\n')
    printf '\033]7501;state=%s:app=chi-run:msg=%s\033\\' "$1" "$msg"
  }
  printf '\033[2m$ %s\033[0m\n' "$1"
  status working "$1"
  bash -c "$1"
  rc=$?
  if [ "$rc" -eq 0 ]; then status done "$1"; else status error "exit $rc: $1"; fi
  printf '\n\033[2m[exit %s]\033[0m\n' "$rc"
  exit "$rc"
  """

  @impl Chi.Extension
  def init(api) do
    block = System.get_env("REX_BLOCK")

    if is_binary(block) and block != "" do
      register_tools(api)
      API.on(api, :session_start, &start/3)
      API.on(api, :session_shutdown, &stop/3)

      API.on(api, :session_info_changed, fn event, ctx, state ->
        {:noreply, label(ctx, event.name, state)}
      end)

      API.on(api, :before_agent_start, fn _, _, state ->
        {:reply, %{sections: %{"rex" => state.context}}, state}
      end)

      API.register_command(api, "rex-diff",
        description: "Open a jj or Git diff in a Rex tab; arguments go to diff",
        handler: &diff/3
      )

      API.register_command(api, "rex-shell",
        description: "Open a shell beside this Chi pane (below, right, left, above)",
        get_argument_completions: fn prefix ->
          for dir <- @directions,
              dir != prefix and String.starts_with?(dir, prefix),
              do: %{value: dir, label: dir}
        end,
        handler: &shell/3
      )
    end

    {:ok,
     %{
       block: block,
       context: nil,
       label: nil,
       model_name: nil,
       ctx: nil,
       runs: %{},
       next: 1,
       watches: %{}
     }}
  end

  defp start(_, %{mode: :interactive, has_ui: true} = ctx, state) do
    API.set_active_tools(ctx.api, Enum.uniq(API.get_active_tools(ctx.api) ++ @tools))
    state = label(ctx, Context.session_name(ctx), %{state | ctx: ctx, model_name: nil})

    args = [
      "__internal",
      "session-start",
      "--agent",
      "chi",
      "--feature-session-naming=#{@naming}"
    ]

    context =
      case rex(ctx, args, 5000) do
        {:ok, output} -> if String.trim(output) != "", do: String.trim(output)
        _ -> nil
      end

    {:noreply, %{state | context: context}}
  end

  defp start(_, _, state), do: {:noreply, state}

  defp stop(event, ctx, state) do
    Enum.each(state.watches, fn {_, pid} -> Process.exit(pid, :kill) end)
    state = if event.reason == :quit, do: label(ctx, nil, state), else: state
    {:noreply, %{state | ctx: nil, watches: %{}}}
  end

  defp diff(args, ctx, state) do
    argv = [
      "window",
      "new",
      "-s",
      state.block,
      "Diff",
      "-c",
      ctx.cwd,
      "--keep-open",
      "--json",
      "--",
      "sh",
      "-c",
      @diff,
      "sh" | String.split(args)
    ]

    run_command(ctx, argv, state)
  end

  defp shell(args, ctx, state) do
    case shell_args(state.block, ctx.cwd, args) do
      {:ok, argv} ->
        run_command(ctx, argv, state)

      {:error, message} ->
        UI.notify(ctx, message, :warning)
        {:noreply, state}
    end
  end

  def shell_args(block, cwd, args) do
    case String.trim(args) do
      dir when dir in ["" | @directions] ->
        dir = if dir == "", do: "below", else: dir
        {:ok, ["split", "-s", block, "-b", block, "--split=#{dir}", "-c", cwd, "--json"]}

      _ ->
        {:error, "Use /rex-shell [below|right|left|above]"}
    end
  end

  defp run_command(%{mode: :interactive, has_ui: true} = ctx, argv, state) do
    case rex(ctx, argv) do
      {:ok, _} -> :ok
      {:error, message} -> UI.notify(ctx, "Rex: #{message}", :error)
    end

    {:noreply, state}
  end

  defp run_command(_, _, state), do: {:noreply, state}

  def readable_name(name) do
    name = String.trim(name || "")

    if name =~ ~r/^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i,
      do: "",
      else: String.slice(name, 0, 128)
  end

  defp label(%{mode: :interactive, has_ui: true} = ctx, name, state) do
    wanted = readable_name(name)

    if wanted == (state.label || "") do
      state
    else
      data = JSON.encode!(%{block_id: state.block, label: wanted})

      case rex(ctx, ["api", "call", "-s", state.block, "session.set_block_label", data], 5000) do
        {:ok, _} -> %{state | label: wanted}
        _ -> state
      end
    end
  end

  defp label(_, _, state), do: state

  defp register_tools(api) do
    register(
      api,
      "set_session_name",
      "Name the Chi session and its Rex pane after the task. Never replaces a user-set name.",
      %{"name" => %{"type" => "string"}},
      ["name"],
      fn args, ctx -> API.call(ctx.api, {:name, args}, 10_000) end
    )

    register(
      api,
      "run_in_pane",
      "Run a user-requested visible command or long-lived server in a Rex pane. Use wait=false for servers. Don't use for ordinary builds or tests.",
      %{
        "command" => %{"type" => "string"},
        "cwd" => %{"type" => "string"},
        "wait" => %{"type" => "boolean"},
        "timeout_seconds" => seconds_schema()
      },
      ["command"],
      &run_in_pane/2
    )

    register(
      api,
      "check_pane",
      "Read, wait for, or stop a run_in_pane command. Stop sends Ctrl+C and closes the pane only after it exits.",
      %{
        "run" => %{"type" => "string"},
        "action" => %{"enum" => ~w(read wait stop)},
        "timeout_seconds" => seconds_schema()
      },
      ["run"],
      &check_pane/2
    )
  end

  defp seconds_schema, do: %{"type" => "integer", "minimum" => 1, "maximum" => 3600}

  defp register(api, name, description, properties, required, execute) do
    API.register_tool(api,
      name: name,
      description: description,
      execution_mode: :sequential,
      default_active: false,
      parameters: %{"type" => "object", "properties" => properties, "required" => required},
      execute: fn _, args, ctx ->
        case execute.(Json.to_plain(args), ctx) do
          {:ok, text} -> {:ok, ToolResult.text(text)}
          {:error, _} = error -> error
        end
      end
    )
  end

  @impl Chi.Extension
  def handle_call({:name, args}, _, state) do
    name = readable_name(args["name"])
    current = Context.session_name(state.ctx)

    cond do
      name == "" ->
        {:reply, {:error, "Use a readable name, not an empty name or ID."}, state}

      readable_name(current) != "" and current != state.model_name ->
        {:reply, {:error, "Not renamed: the user already named this session."}, state}

      true ->
        API.set_session_name(state.ctx.api, name)
        {:reply, {:ok, "Session named #{name}."}, %{state | model_name: name}}
    end
  end

  def handle_call({:add, pane, cmd}, _, state) do
    id = "run-#{state.next}"
    run = %{id: id, pane: pane, command: cmd, block: state.block}
    {:reply, run, %{state | next: state.next + 1, runs: Map.put(state.runs, id, run)}}
  end

  def handle_call(:runs, _, state), do: {:reply, {state.block, state.runs}, state}

  def handle_call({:forget, id}, _, state) do
    {pid, watches} = Map.pop(state.watches, id)
    if pid, do: Process.exit(pid, :kill)
    {:reply, :ok, %{state | runs: Map.delete(state.runs, id), watches: watches}}
  end

  def handle_call({:watch, run}, _, state) do
    if Map.has_key?(state.watches, run.id) do
      {:reply, :ok, state}
    else
      parent = self()
      ctx = state.ctx

      pid =
        spawn(fn ->
          code = wait_for(ctx, run, 3600)
          output = if is_integer(code) and code != 130, do: capture(ctx, run)
          send(parent, {:runner_exit, run, self(), code, output})
        end)

      {:reply, :ok, %{state | watches: Map.put(state.watches, run.id, pid)}}
    end
  end

  @impl Chi.Extension
  def handle_info({:runner_exit, run, pid, code, output}, state) do
    if state.watches[run.id] == pid do
      if is_binary(output) and state.ctx do
        message = "#{run.id} (#{run.command}) exited with status #{code}."
        busy = not Context.idle?(state.ctx)
        if code != 0 and not busy, do: UI.notify(state.ctx, message, :warning)

        API.send_message(
          state.ctx.api,
          %{
            custom_type: "chi-rex-run",
            content: message <> "\n\n" <> tail(output, 30),
            display: true
          },
          deliver_as: if(busy, do: :steer, else: :next_turn)
        )
      end

      {:noreply, %{state | watches: Map.delete(state.watches, run.id)}}
    else
      {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  defp run_in_pane(args, ctx) do
    {block, runs} = API.call(ctx.api, :runs)
    cwd = Path.expand(args["cwd"] || ctx.cwd, ctx.cwd)
    for {id, run} <- runs, is_integer(exit_status(ctx, run)), do: forget(ctx, run, id)
    size = block_json(ctx, block, block, "size")

    direction =
      if is_integer(size["columns"]) and size["columns"] >= 160, do: "right", else: "below"

    argv = [
      "split",
      "-s",
      block,
      "-b",
      block,
      "--split=#{direction}",
      "--ratio",
      "40",
      "-c",
      cwd,
      "--label",
      "Chi run",
      "--focus=false",
      "--keep-open",
      "--json",
      "--",
      "sh",
      "-c",
      @runner,
      "sh",
      args["command"]
    ]

    with {:ok, response} <- rex(ctx, argv),
         %{"block_ids" => [pane | _]} when is_binary(pane) <- decode(response) do
      run = API.call(ctx.api, {:add, pane, args["command"]})

      code =
        if args["wait"] != false,
          do: wait_for(ctx, run, args["timeout_seconds"] || 600),
          else: exit_status(ctx, run)

      if ctx.tool && Tool.aborted?(ctx.tool) do
        request_stop(ctx, run)
        report(ctx, run, wait_for(%{ctx | tool: nil}, run, 5))
      else
        if is_nil(code), do: API.call(ctx.api, {:watch, run})
        report(ctx, run, code)
      end
    else
      {:error, _} = error -> error
      _ -> {:error, "Rex didn't return a pane ID. Check your tabs before retrying."}
    end
  end

  defp check_pane(args, ctx) do
    {_, runs} = API.call(ctx.api, :runs)

    case {runs[args["run"]], args["action"]} do
      {nil, _} ->
        {:error, "Unknown run #{args["run"]}."}

      {run, "stop"} ->
        with {:ok, _} <- request_stop(ctx, run) do
          case wait_for(ctx, run, 10) do
            code when is_integer(code) ->
              result = report(ctx, run, code)
              forget(ctx, run, run.id)
              result

            nil ->
              {:ok, "Sent Ctrl+C; the command hasn't exited, so its pane was kept."}
          end
        end

      {run, "wait"} ->
        report(ctx, run, wait_for(ctx, run, args["timeout_seconds"] || 600))

      {run, _} ->
        report(ctx, run, exit_status(ctx, run))
    end
  end

  defp request_stop(ctx, run),
    do: rex(ctx, ["send-key", "-s", run.block, "-b", run.pane, "ctrl+c"])

  defp forget(ctx, run, id) do
    case rex(ctx, ["block", "close", "-s", run.block, run.pane]) do
      {:ok, _} -> API.call(ctx.api, {:forget, id})
      _ -> :ok
    end
  end

  defp wait_for(ctx, run, seconds) do
    opts = [cwd: ctx.cwd, timeout: (seconds + 3) * 1000, max_buffer: 128 * 1024]
    opts = if ctx.tool, do: Keyword.put(opts, :abort, ctx.tool.abort), else: opts

    result =
      API.exec(
        ctx.api,
        "rex",
        ["wait", "-s", run.block, run.pane, "--for", "#{seconds}s", "--json"],
        opts
      )

    exit_code(decode(result.stdout)) || exit_status(ctx, run)
  end

  def exit_code(code) when is_integer(code), do: code
  def exit_code(%{"exit_code" => code}) when is_integer(code), do: code
  def exit_code(%{"code" => code}) when is_integer(code), do: code
  def exit_code(%{"payload" => data}), do: exit_code(data)
  def exit_code(_), do: nil

  defp exit_status(ctx, run) do
    data = block_json(ctx, run.block, run.pane, "process")
    exit_code(data["last_exit"])
  end

  defp block_json(ctx, block, pane, method) do
    case rex(ctx, ["block", "call", "-s", block, "-b", pane, method]) do
      {:ok, output} -> decode(output)
      _ -> %{}
    end
  end

  defp report(ctx, run, code) do
    head =
      if is_integer(code),
        do: "#{run.id} exited with status #{code}.",
        else: "#{run.id} has no exit status yet; use check_pane."

    {:ok, head <> "\n\n" <> capture(ctx, run)}
  end

  defp capture(ctx, run) do
    case rex(ctx, ["capture", "-s", run.block, "-b", run.pane, "--trim", "--unwrap"], 15_000) do
      {:ok, output} -> tail(output, 400)
      {:error, error} -> "(Couldn't capture pane: #{error})"
    end
  end

  def tail(text, lines) do
    text = text |> String.split("\n") |> Enum.take(-lines) |> Enum.join("\n")
    String.slice(text, max(0, String.length(text) - 30_000), 30_000)
  end

  defp rex(ctx, args, timeout \\ 10_000) do
    case API.exec(ctx.api, "rex", args,
           cwd: ctx.cwd,
           timeout: timeout,
           max_buffer: 2 * 1024 * 1024
         ) do
      %{code: 0, stdout: output} ->
        {:ok, output}

      %{stderr: stderr, stdout: stdout, code: code} ->
        error = [stderr, stdout] |> Enum.find("command exited #{code}", &(String.trim(&1) != ""))
        {:error, error |> String.trim() |> String.slice(0, 600)}
    end
  end

  defp decode(output) do
    case JSON.decode(output) do
      {:ok, object} when is_map(object) -> object
      _ -> %{}
    end
  end
end
