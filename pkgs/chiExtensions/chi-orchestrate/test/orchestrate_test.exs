Code.require_file("../extension/chi-orchestrate.ex", __DIR__)
ExUnit.start()

defmodule ChiOrchestrateTest do
  use ExUnit.Case, async: true
  alias Chi.Ext.ChiOrchestrate.Core

  test "worktrees and UUIDs are stable and independent for same-named repos" do
    one = Core.worktree("/workers", "/a/repo", "demo", "T1")
    two = Core.worktree("/workers", "/b/repo", "demo", "T1")
    refute one == two
    assert String.ends_with?(one, "/demo/t1")

    assert Core.session_id(one) =~
             ~r/^[\da-f]{8}-[\da-f]{4}-8[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/

    refute Core.session_id(one) == Core.session_id(two)
    assert Core.branch("demo", "T1", "Fix: redirect") == "demo/t1-fix-redirect"
  end

  test "requires the exact task ID, retains tracker sections and scopes repo rules" do
    doc =
      "## Goal\n\nOne goal\n\n## Tasks\n\n- T10: Later\n- T2: Now\n\n## Worker rules\n\nBase\n### repo\nLocal\n### other\nRemote\n\n## Workers\n\nOld\n\n## Notes\n\nKeep\n"

    assert {:error, _} = Core.tracker_ready(doc, "T1")
    assert :ok = Core.tracker_ready(doc, "T2")
    assert Core.rules(doc, "/tmp/repo") == "Base\nLocal"

    out =
      Core.workers_table(doc, [
        %{"task" => "T2", "title" => "Title | with pipe", "status" => "working"}
      ])

    assert out =~ "Title \\| with pipe"
    assert out =~ "## Notes\n\nKeep"
    refute out =~ "Old"
  end

  test "reports only finished active-branch turns after the saved cursor" do
    entries = [
      message("1", nil, %{"role" => "user", "content" => "[Coordinator]\nFirst"}),
      response("2", "1", "toolUse", ""),
      response("3", "2", "stop", "Already read"),
      message("4", "3", %{"role" => "user", "content" => "User follow-up"}),
      response("5", "4", "stop", "Old branch"),
      response("6", "4", "stop", "New branch")
    ]

    branch = Core.active_branch(entries)
    assert [%{id: "6", answer: "New branch", wake: false}] = Core.finished_turns(branch, "3")
    assert [%{id: "3", wake: true}, %{id: "6"}] = Core.finished_turns(branch, nil)
  end

  test "rejects ambiguous model names and preserves thinking level" do
    models = [%{provider: "a", id: "model"}, %{provider: "b", id: "model"}]
    assert {:ok, "a/model:high"} = Core.resolve_model("a/model:high", models)
    assert {:error, _} = Core.resolve_model("model", models)
  end

  defp message(id, parent, body),
    do: %{"type" => "message", "id" => id, "parentId" => parent, "message" => body}

  defp response(id, parent, reason, text),
    do:
      message(id, parent, %{
        "role" => "assistant",
        "stopReason" => reason,
        "content" => [%{"type" => "text", "text" => text}]
      })
end
