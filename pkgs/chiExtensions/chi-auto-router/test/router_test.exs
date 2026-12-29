Code.require_file("../extension/chi-auto-router.ex", __DIR__)
ExUnit.start()

defmodule ChiAutoRouterTest do
  use ExUnit.Case, async: true

  alias Chi.Ext.ChiAutoRouter
  alias Chi.Ext.ChiAutoRouter.{Classifier, Core, Router}
  alias Chi.Extension.Test
  alias Chi.View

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

  test "the classifier: bounded input, an answer in JSON, whatever stands around it" do
    assert String.length(Classifier.input(String.duplicate("a", 3000), "")) < 2100
    assert Classifier.input(" Fix it ", "found") == ~s({"context":"found","request":"Fix it"})

    answer =
      ~s(```json\n{"level": "hard", "rationale": "Two\\nlines", "needs_context": false}\n```)

    assert Core.suggestion(answer) ==
             {:ok, %{level: "hard", rationale: "Two lines", needs_context: false}}

    assert {:error, _} = Core.suggestion(~s({"level": "medium"}))
    assert {:error, _} = Core.suggestion("I would say hard.")
    assert {:error, _} = Core.suggestion(~s({"level": "hard"} or {"level": "simple"}))
  end

  # -- the whole way, with a job that the test plays ---------------------------------------

  test "a request goes to the cheapest model for the decision, then to the chosen one" do
    job =
      play(fn
        {:progress, "assessing route…"} ->
          :ok

        {:complete, ~s({"request":"Fix a bug"}), options} ->
          assert options[:model].id == @terra and options[:timeout_ms] == 10_000

          {:ok,
           %{
             text:
               ~s({"level": "complex", "rationale": "No reproduction.", "needs_context": false})
           }}
      end)

    assert %{model: %{id: @sol}, thinking_level: :high, state: state} = route(request(), job)

    assert state == %{
             "phase" => "routed",
             "level" => "complex",
             "why" => "No reproduction.",
             "target" => %{"id" => @sol, "effort" => "high"},
             "record" =>
               "Routed to #{@sol} · high thinking (classified; complex → complex)\nWhy: No reproduction."
           }

    # it stays there without asking, also with what an older version has saved
    turn = %{request(:continuation) | state: Map.delete(state, "why")}

    assert %{model: %{id: @sol}, thinking_level: :high} =
             route(turn, play(fn _ -> flunk("asked") end))
  end

  test "extreme: asked for by its price; a no and Escape are not the same; nobody there" do
    req = %{request(:user, :high) | state: %{"level" => "hard", "why" => "Races."}}

    asked = fn answer ->
      fn {:confirm, title, text} ->
        assert title == "Use #{@astra} · xhigh thinking?"

        assert text =~ "7.1×" and text =~ "Declining uses #{@sol} · max thinking." and
                 text =~ "Why: Races."

        answer
      end
    end

    assert %{model: %{id: @astra}, state: %{"extreme" => "approved"}} =
             route(req, play(asked.(true)))

    assert %{model: %{id: @sol}, state: %{"extreme" => "declined"}} =
             route(req, play(asked.(false)))

    alone = play(fn _ -> flunk("asked") end, asks: :never)
    assert %{model: %{id: @sol}, state: state} = route(req, alone)
    refute Map.has_key?(state, "extreme")
  end

  test "a failed or late decision, an abort, and no model at all" do
    failed =
      play(fn
        {:complete, _, _} -> {:error, "overloaded"}
        _ -> :ok
      end)

    assert %{state: %{"phase" => "fallback", "record" => record}} = route(request(), failed)
    assert record =~ "failed or timed out"

    late =
      play(fn
        {:complete, _, _} -> {:error, :timeout}
        _ -> :ok
      end)

    assert %{state: %{"phase" => "fallback"}} = route(request(), late)

    aborted =
      play(fn
        {:complete, _, _} -> {:error, :aborted}
        _ -> :ok
      end)

    assert route(request(), aborted) == {:error, "Auto route classification cancelled."}

    nothing =
      Test.job(fn _ -> :ok end, asks: :now, models: [%{ready(model(@sol)) | ready?: false}])

    assert {:error, text} = route(request(), nothing)
    assert text =~ "/login"
  end

  test "the decision in the conversation" do
    entry = &%{data: %{"modelId" => &1, "state" => %{"record" => &2}}}
    shown = ChiAutoRouter.decision(entry.("auto-gpt", "Routed to X (classified)\nWhy: Hard."))
    why = View.text(muted: "Why: Hard.")
    assert shown == View.new("Routed to X (classified)", [why], open: true)

    assert ChiAutoRouter.decision(entry.("auto-claude", "Alone")) ==
             View.new("Alone", [], open: true)

    assert ChiAutoRouter.decision(entry.("another", "Routed")) == nil
    assert ChiAutoRouter.decision(%{data: nil}) == nil
  end

  test "two models, under the names they always had" do
    assert Enum.sort(for p <- ChiAutoRouter.providers(Test.ctx()), do: p.id) ==
             ["anthropic/auto-claude", "openai-codex/auto-gpt"]
  end

  defp play(fun, options \\ []) do
    models = Enum.map([@terra, @sol, @astra], &ready(model(&1)))
    Test.job(fun, Keyword.merge([asks: :now, models: models], options))
  end

  defp ready(model), do: Map.merge(model, %{type: :chat, ready?: true})
  defp route(request, job), do: Router.route(request, job, %{"provider" => @provider})

  defp request(reason \\ :user, effort \\ :medium) do
    %{
      model: model("auto-gpt"),
      thinking_level: effort,
      reason: reason,
      previous: nil,
      failed: nil,
      state: nil,
      messages: [user("Fix a bug")]
    }
  end

  defp user(text), do: %{type: :user, text: text}

  defp tool(text, failed \\ false),
    do: %{type: :tool_result, tool_name: "read", text: text, error?: failed}

  defp model(id, provider \\ @provider),
    do: %{provider: provider, id: id, name: id, api: "openai-codex-responses"}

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
