# chi-rex

Chi's Rex integration is loaded when `my-home.rex.enable` is on. Inside an interactive Rex pane it adds the Rex session-start hook's context, mirrors Chi session names to the pane, and exposes `set_session_name` without overriding user-set names. The Rex session-naming hint follows `my-home.rex.sessionNaming`.

- `/rex-shell [below|right|left|above]` opens a shell beside Chi.
- `/rex-diff [args]` opens a `jj` or Git diff in a separate tab.
- `run_in_pane` starts a visible command without stealing focus; `check_pane` reads, waits for, or stops it. Use these for long-lived servers and watchers or when the user explicitly asks to watch a command. Background exits are reported while this Chi session is open. Pane output returned to the model is bounded; the rest remains in Rex scrollback.

Chi itself handles Rex terminal status and session resume; the extension doesn't emit competing resume records.
