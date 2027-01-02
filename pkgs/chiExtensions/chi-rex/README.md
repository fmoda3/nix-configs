# chi-rex

Chi's Rex integration is loaded when `my-home.rex.enable` is on. Inside an interactive Rex pane it adds the Rex session-start hook's context, mirrors Chi session names to the pane, and exposes `set_session_name` without overriding user-set names. The Rex session-naming hint follows `my-home.rex.sessionNaming`; `/settings` (Extension: chi-rex) can change it.

`chi-rex.tui.ex` tells the other part in which pane the terminal is. Commands and the model's tools work in the pane of the terminal that has asked. Asked from a terminal outside of Rex, they work in the Rex pane that came last of those still attached.

Terminals may come and go while the session goes on:

- A pane that a terminal has left loses the session's name, and nothing opens there any more. If another session of the same chi is in that pane by then, its name stays.
- Without a terminal in Rex, tools and commands stay and answer "No Rex window is attached to this session now." The list of tools and the `rex` section of the system prompt stay the same, so that the provider's prompt cache holds. The section is therefore the one for the first pane until `/reload`; `$REX_BLOCK` in the shell of the model follows the terminals.
- A command of `run_in_pane` goes on, and `check_pane` reaches it, when the terminal that started it has gone.

- `/rex-shell [below|right|left|above]` opens a shell beside Chi.
- `/rex-diff [args]` opens a `jj` or Git diff in a separate tab.
- `run_in_pane` starts a visible command without stealing focus; `check_pane` reads, waits for, or stops it. Use these for long-lived servers and watchers or when the user explicitly asks to watch a command. Background exits are reported while this Chi session is open. Escape during a wait sends Ctrl+C to the pane. Pane output returned to the model is bounded; the rest remains in Rex scrollback.

Chi itself handles Rex terminal status and session resume; the extension doesn't emit competing resume records.
