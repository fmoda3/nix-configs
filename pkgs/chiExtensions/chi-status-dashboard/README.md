# chi-status-dashboard

A native Elixir port of `pi-status-dashboard` for Chi's interactive footer. Home Manager loads it wherever `home/chi` is enabled. Use `/status-dashboard` to toggle it, or `/status-dashboard on` and `/status-dashboard off` to set it explicitly. Off restores Chi's built-in footer. The dashboard uses the same hardcoded Catppuccin Frappé palette as the Pi original, regardless of Chi's active theme.

The panels show the selected model and thinking level, session token/cache/cost totals, current context usage, session and agent runtime, Git branch/worktree and tracked changes against `HEAD`, and extension statuses. Quota windows are shown when Anthropic or Codex reports them for the active provider's Chi OAuth login: read at the start and every minute, by Chi, so the extension never sees the token. Pi-specific virtual model routing and Pi/Codex CLI credential fallbacks are not used.

`chi-status-dashboard.ex` collects and publishes, `chi-status-dashboard.tui.ex` draws.

Try it from the checkout without switching Home Manager:

```sh
chi -e "$PWD/pkgs/chiExtensions/chi-status-dashboard/extension/chi-status-dashboard.ex"
```

Run the tests with Elixir (matching Chi's toolchain) and the installed Chi release on the code path:

```sh
chi_root=$(dirname "$(dirname "$(realpath "$(command -v chi)")")")
elixir -pa "$chi_root/lib/*/ebin" pkgs/chiExtensions/chi-status-dashboard/test/dashboard_test.exs
```
