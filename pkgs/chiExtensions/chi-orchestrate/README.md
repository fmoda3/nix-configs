# chi-orchestrate

`/orchestrate [name]` opens or resumes a named tracker under the home repository's `.chi/orchestrations/`. Fill in **Goal**, **Tasks** (`T1`, `T2`, …), and any **Worker rules** before calling `dispatch`. Workers run in background Rex tabs and separate Git worktrees. `message_worker` queues instructions and can reopen the same worker session. `close_worker` keeps the branch and session; it refuses unknown/busy/blocked tabs and dirty worktrees unless forced. `/orchestrate off` leaves workers running. Don't force a close without explicit user approval.

The tracker and worker history survive session resume. Rex status events update the tracker; a two-second check backs up report delivery and checks the worker inbox, including when Rex events aren't available. Worker replies to the coordinator wake it; replies to the user in a worker tab arrive on the coordinator's next turn. Workers start from the local `origin/HEAD` (or `HEAD` if unavailable), without an implicit fetch. `after` can select a dependency's branch in the same repository. Another live coordinator's lock is not overwritten.

- `CHI_ORCHESTRATE_ROOT` overrides the worker worktree root (`~/.chi/orchestrations`).
- `CHI_ORCHESTRATE_CHI` overrides the worker executable (`chi`).
- Run `python3 pkgs/chiExtensions/chi-orchestrate/test/rex_integration.py` for a real Chi coordinator/worker smoke test with a fake Rex CLI, a temporary Git repository, and no model network calls.
