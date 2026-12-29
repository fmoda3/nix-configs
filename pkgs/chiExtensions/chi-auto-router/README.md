# chi-auto-router

Elixir port of `pi-auto-router`, using Chi's extension API 1.0 (`providers/1`). Select `anthropic/auto-claude` or `openai-codex/auto-gpt` from `/model`, or start Chi with `--model openai-codex/auto-gpt:medium`. Home Manager loads the extension but does not change the default model. Each Auto model uses only its own provider's authenticated catalog, regardless of the model scope.

The router uses the same six pinned rungs as Pi. It classifies the first request on the cheapest available non-premium rung. Document, issue, and URL references initially scout; once successful tool output is available, it reclassifies with a bounded excerpt. The original prompt is unchanged. A failed classification uses an affordable fallback and retries classification on the next prompt. Choosing `minimal`, `low`, `medium`, `high`, or `xhigh` is an offset of −2, −1, 0, +1, or +2 rungs, applied on the next user turn. Interactive sessions ask before routing to `extreme`; noninteractive sessions fall back unless the branch already records an approval. Continuations and retries stick to their route.

Decisions and confirmation answers are saved in Chi's branch-local virtual-model state. Routing decisions appear in the transcript; classifier requests don't add to the main conversation context, but their cost is counted as the session's, under `chi-auto-router`. The classifier answers in JSON. Chi's built-in footer shows the routed model. The separate `chi-status-dashboard` footer is unchanged.

Try the extension directly:

```sh
chi -e "$PWD/pkgs/chiExtensions/chi-auto-router/extension/chi-auto-router.ex" --model openai-codex/auto-gpt:medium
```
