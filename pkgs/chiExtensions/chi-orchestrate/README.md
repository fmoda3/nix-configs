# chi-orchestrate

`/orchestrate [name]` opens or resumes a named tracker under the home repository's `.chi/orchestrations/`. Fill in **Goal**, **Tasks** (`T1`, `T2`, …), and any **Worker rules** before calling `dispatch`. Each worker has a Git worktree and branch of its own, and runs in a Rex tab (the default) or as a session of the coordinator's chi ([below](#workers-in-sessions)). `message_worker` queues instructions and can reopen the same worker session. `close_worker` keeps the branch and session; it refuses unknown/busy/blocked tabs and dirty worktrees unless forced. `/orchestrate off` leaves workers running. Don't force a close without explicit user approval.

The tracker and worker history survive session resume. Two parts: `chi-orchestrate.ex` does the work, `chi-orchestrate.tui.ex` says in which Rex pane the terminal is. Without a terminal (`chi -p`, RPC mode) nothing happens. Rex status events update the tracker; a two-second check backs up report delivery and checks the worker inbox, including when Rex events aren't available. The coordinator is woken by every answer that it waits for: from its message on until there is one, also if you typed something meanwhile, and later when a program or an agent wakes the worker that was started for the coordinator's task. What you begin in a worker yourself is told too, but wakes nobody. While the coordinator works, reports wait and come together when it is done. Each comes once. Workers start from the local `origin/HEAD` (or `HEAD` if unavailable), without an implicit fetch. `after` can select a dependency's branch in the same repository. Another live coordinator's lock is not overwritten. Escape during `dispatch` takes a worktree back that is still being made; after that the worker is started all the same.

Windows may come and go while the session goes on (chi's background, or another session on the screen). For workers in tabs:

- Tabs open from the pane of the window that asks; asked from outside of Rex, from the Rex window that came last of those attached. With none, `dispatch` and reopening a worker say so and do nothing.
- Without a window in Rex the look at reports goes on. `message_worker` and `close_worker` go through the worker's own pane.
- `close_worker` (both kinds) refuses without `force` when something is not committed, new files included, whatever `status.showUntrackedFiles` says in your Git configuration, or when a commit is on no branch. What Git ignores goes with the worktree.
- `close_worker` removes a worktree only when it is certain that the worker's tab is closed, also with `force`. When Rex is slow or doesn't run, when the worker's pane is closed and no window in Rex is there to look for other panes of its tab, or when it isn't known whether a tab was opened, it says so and changes nothing.
- While a worker in a tab is starting, working or blocked, chi shows "T1 at work" (above the input, in the list of all sessions and in `chi background`), the session stays open, and who leaves reads `Still working: Orchestrate: …`. When none is, nothing is said, chi puts the session away after ten minutes, and the orchestration's lock is free. Opened again, it goes on: orchestration, workers, and what they have said meanwhile.
- `rex events`, by which it hears of the tabs, is only its helper: chi doesn't name it, and it holds nothing. That needs a chi with `start_program(…, helper: true)`. An older one takes it for a program of yours: it says `Still running: rex events …` when you leave, and keeps the session open until you end it or type `/orchestrate off`.
- Workers start with `CHI_BACKGROUND=0`, whatever the settings say: they end with their tab.

## Workers in sessions

A trial, off by default. The coordinator's chi opens the worker as an agent of its own: no tab. It needs a chi with T259 (`take_over:`, not on main yet on 31 December 2026), and that the coordinator runs in the background (`CHI_BACKGROUND=1 chi`, or `"background": true` in your `settings.json`); without that `dispatch` refuses, as all workers would end with the window. With an older chi workers in tabs are as before, and it says that sessions need a newer one.

**Turn it on** for one task by asking the coordinator for it ("dispatch T3 as a session"), or for all new ones in `/settings`, or in `settings.json`:

```json
{"extensionSettings": {"chi-orchestrate": {"workers": "session"}}}
```

A worker stays what it began as. The Workers table says which is one: `idle (session)`. Both kinds can be in one orchestration, with the same worktrees, branches, briefs, rules, models and reports.

| | |
|---|---|
| See them | the footer says `orchestrating: demo · T1, T3 at work · T2 waiting for you`; Ctrl+S, Right on the coordinator; Enter goes there, Left goes back |
| `/orchestrate show T3` | a pane beside your Rex window, with `chi attach` on that worker. Closing it ends nothing. Outside of Rex it says the command. For a worker in a tab: goes to its tab |
| It asks you something | the question is in the coordinator and in the worker, the first answer counts. The coordinator reads that it waits |
| You write to it | the coordinator reads the answer, and is not woken for it, unless it still waited for one itself |
| You press Escape in it | the coordinator reads that you have stopped it, and is not woken |
| `message_worker` | at work, it gets the message at its next step; else it starts. If it has ended it is opened again as it was |
| `close_worker` | ends the session with its programs, waits until chi says that it has ended, then removes the worktree by the same rules as for a tab. Refused without `force` while it works, a program or an agent of its own does, it waits for you, or you are in it; always refused when another chi has it open |

- **It lives in the coordinator's session.** As long as one works, that stays open, also without a window. When all rest it is put away after ten minutes, and the workers with it. Opened again, workers are opened only when they get a message. What you said to one alone meanwhile is told then.
- **When chi crashes, all of them are cut off.** With the next opening of the coordinator it reads who was, and nothing goes on by itself: say "have them go on".
- **`/orchestrate off`** leaves them running, as long as this session is open. What they say meanwhile is told when it is on again.
- Each worker loads your extensions and starts your MCP servers for itself. Twenty can be open at a time.

## A new coordinator

You typed `/new` by mistake, or the old coordinator has become too long: type `/orchestrate <name>` in the new session. It asks once, `Take over 3 workers of the session …?`, and lists them. With *Yes* they are the new session's: what works goes on without noticing, and every answer that was not reported yet is reported there. With *No* it coordinates without them, and they stay whose they are.

- **The old session** is put away by that, if no window shows it and nothing goes on in it but the work of its workers. Else nothing is changed, and the text says what it is: `a window shows it`, `it is working` (a report has just woken it: try again a moment later).
- **Opened again, the old one** says `T1, T2 belong to the session …` and leaves them alone. `/orchestrate <name>` there takes them back in the same way.
- **Workers in tabs** go along. But as long as one is at work, the old coordinator stays: go there, type `/orchestrate off`, and then `/orchestrate <name>` in the new one.
- **After a crash or an update** it is the same: the old session need not be opened.
- Closed workers stay with the old one. So does one whose worktree or session file is gone, with the reason. A fork of the coordinator is a new session like any other.
- What the old one was told already is not told again: it is in the tracker, or in that session.
- Who they are is in `.chi/orchestrations/<name>/workers.json`, which the coordinator writes at each change. An orchestration of before 1.2.0 has one as soon as its old coordinator was opened once with this version.

## Variables and tests

- `CHI_ORCHESTRATE_ROOT` overrides the worker worktree root (`~/.chi/orchestrations`).
- `CHI_ORCHESTRATE_CHI` overrides the worker executable (`chi`), also for `chi attach` in the pane of `show`.
- Run `python3 pkgs/chiExtensions/chi-orchestrate/test/rex_integration.py` for a real Chi coordinator/worker smoke test with a fake Rex CLI, a temporary Git repository and HOME, an environment without your keys, and no model network calls. It uses `../chi-rex` as well, and terminals from `chi_pty`, which chi brings.
