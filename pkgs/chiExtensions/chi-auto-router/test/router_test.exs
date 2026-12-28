Code.require_file("../extension/chi-auto-router.ex", __DIR__)
ExUnit.start()

defmodule ChiAutoRouterTest do
  use ExUnit.Case, async: true

  alias Chi.AI.ModelRouter.Request
  alias Chi.AI.Types.{Model, TextContent, ToolResultMessage, UserMessage}
  alias Chi.Ext.ChiAutoRouter.{Classifier, Core, Router}

  @provider "openai-codex"
  @terra "gpt-6.1-terra"
  @sol "gpt-6.2-sol"
  @astra "gpt-6.3-astra"

  test "keeps the whole fallback rung and never matches another family or a later model" do
    models = [model("gpt-6.4-sol"), model(@sol, "other"), model(@terra)]

    assert %{model: %{id: @terra}, thinking_level: :low, level: "trivial"} =
             Core.resolve(@provider, "moderate", models, false)

    assert Core.normalize("CLAUDE-OPUS-5-6-20260101") == "claude-opus-5-6"
  end

  test "classifies once, saves branch state and reapplies the effort offset only on new user turns" do
    classify = fn model, prompt, context ->
      assert model.id == @terra and prompt == "Fix a bug" and context == ""
      suggestion("moderate")
    end

    result = decide(request(), classify)

    assert %{model: %{id: @sol}, thinking_level: :medium, state: %{"level" => "moderate"}} =
             result

    turn = %{request(:continuation, :high) | state: result.state, previous: result}
    assert %{thinking_level: :medium} = decide(turn)
    later = %{turn | reason: :user}
    assert %{thinking_level: :high, state: %{"level" => "moderate"}} = decide(later)
    assert %{thinking_level: :medium} = decide(%{later | reason: :retry, failed: result})
  end

  test "scouts references, then classifies with bounded successful tool output" do
    assert Core.references?("Implement PROJ-123 from docs/plan.md")
    refute Core.references?("explain UTF-8 handling in src/hello.ts")
    prompt = user("Implement PROJ-123")
    first = decide(%{request() | messages: [prompt]})
    assert %{thinking_level: :low, state: %{"phase" => "scouting"}} = first

    no_context = %{
      request(:continuation)
      | state: first.state,
        messages: [prompt, tool("failed", true)]
    }

    assert %{thinking_level: :low} = decide(no_context)

    with_context = %{
      no_context
      | messages: no_context.messages ++ [tool(String.duplicate("a", 4000))]
    }

    classifier = fn _, "Implement PROJ-123", excerpt ->
      refute excerpt =~ "failed"
      assert String.length(excerpt) < 3100
      suggestion("hard")
    end

    assert %{thinking_level: :max, state: %{"level" => "hard"}} = decide(with_context, classifier)
  end

  test "extreme requires approval once, including when the effort offset caused it" do
    req = request(:user, :high)
    classifier = fn _, _, _ -> suggestion("hard") end
    no_ui = decide(req, classifier)
    assert %{model: %{id: @sol}, thinking_level: :max} = no_ui
    refute Map.has_key?(no_ui.state, "extreme")

    declined =
      decide(req, classifier, fn target, cheaper, _ ->
        assert target.model.id == @astra and cheaper.model.id == @sol
        "declined"
      end)

    assert declined.state["extreme"] == "declined"
    assert %{model: %{id: @sol}} = decide(%{req | state: declined.state})
    approved = decide(req, classifier, fn _, _, _ -> "approved" end)
    assert %{model: %{id: @astra}, state: %{"extreme" => "approved"}} = approved
    assert %{model: %{id: @astra}} = decide(%{req | state: approved.state})
  end

  test "an outage never selects an extreme rung and the next prompt reclassifies" do
    req = request(:user, :xhigh)
    first = decide(req, fn _, _, _ -> {:error, "timeout"} end)
    assert %{model: %{id: @sol}, state: %{"phase" => "fallback", "record" => record}} = first
    assert record =~ "timeout"
    refute Map.has_key?(first.state, "level")

    assert %{state: %{"level" => "simple"}} =
             decide(%{req | state: first.state}, fn _, _, _ -> suggestion("simple") end)
  end

  test "classifier limits input and skips forced tools on adaptive-only Claude models" do
    assert String.length(Classifier.classifier_input(String.duplicate("a", 3000), "")) < 2100
    claude = %{model("claude-opus-5-6", "anthropic") | api: "anthropic-messages"}
    refute Classifier.options(claude, nil)[:tool_choice]
    assert Classifier.options(model(@terra), nil)[:tool_choice] == :required
    assert {:error, _} = Core.suggestion(%{"level" => "medium"})
  end

  defp request(reason \\ :user, effort \\ :medium) do
    %Request{
      model: model("auto-gpt"),
      thinking_level: effort,
      reason: reason,
      messages: [user("Fix a bug")]
    }
  end

  defp user(text), do: %UserMessage{content: text, timestamp: 0}

  defp tool(text, failed \\ false),
    do: %ToolResultMessage{
      tool_call_id: "tool",
      tool_name: "read",
      content: [%TextContent{text: text}],
      is_error: failed,
      timestamp: 0
    }

  defp model(id, provider \\ @provider),
    do: %Model{
      provider: provider,
      id: id,
      api: "openai-codex-responses",
      reasoning: true,
      thinking_level_map: %{xhigh: "xhigh", max: "max"}
    }

  defp suggestion(level),
    do: {:ok, %{level: level, rationale: "A concrete reason.", needs_context: false}}

  defp decide(
         req,
         classify \\ fn _, _, _ -> flunk("unexpected classification") end,
         confirm \\ fn _, _, _ -> nil end
       ),
       do:
         Router.decide(
           req,
           @provider,
           Enum.map([@terra, @sol, @astra], &model/1),
           classify,
           confirm
         )
end
