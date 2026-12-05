/**
 * Pure core of pi-orchestrate: names, paths, state, the tracker's Runs table,
 * what to refuse, and the prompt section. No I/O here; index.ts does the file
 * system, pi-subagents RPC, Rex, and UI.
 */

/** The mode as recorded in the session: on for one orchestration, or off. */
export type Mode =
  | { readonly kind: "on"; readonly name: string; readonly path: string }
  | { readonly kind: "off" };

export type RunStatus = "running" | "completed" | "failed" | "paused" | "stopped" | "closed";

/** One worker run, tied to a tracker task. A follow-up is a new run of the same task. */
export interface RunRecord {
  readonly runId: string;
  readonly taskId: string;
  readonly title: string;
  readonly agent: string;
  readonly status: RunStatus;
  readonly started: string;
  readonly finished?: string;
  /** The run this one continues, for follow-ups. */
  readonly continues?: string;
  /** The task's git worktree and branch, shared by its runs. */
  readonly worktree?: string;
  readonly branch?: string;
  /** The Rex tab the run opened, when it could be told apart. */
  readonly tabId?: string;
}

export const ENTRY_TYPE = "orchestrate";
export const RUN_ENTRY_TYPE = "orchestrate-run";
export const DIR = ".pi/orchestrations";
export const RUNS_HEADING = "Runs";

type Entry = { type: string; customType?: string; data?: unknown };

/** A file-safe name: lowercase words joined by hyphens, or "" if none. */
export function slugify(raw: string): string {
  return raw
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 64);
}

export function trackerPath(root: string, name: string): string {
  return `${root.replace(/\/+$/, "")}/${DIR}/${name}.md`;
}

/** Orchestration names from the tracker directory's file names, sorted. */
export function namesFromFiles(files: readonly string[]): string[] {
  return files
    .filter((f) => f.endsWith(".md"))
    .map((f) => f.slice(0, -3))
    .filter((n) => n !== "" && slugify(n) === n)
    .sort();
}

/** What `/orchestrate ARGS` asks for. */
export type Request =
  | { readonly kind: "off" }
  | { readonly kind: "pick" }
  | { readonly kind: "open"; readonly name: string }
  | { readonly kind: "invalid"; readonly raw: string };

export function parseArgs(args: string): Request {
  const raw = args.trim();
  if (raw === "") return { kind: "pick" };
  if (raw === "off") return { kind: "off" };
  const name = slugify(raw);
  return name ? { kind: "open", name } : { kind: "invalid", raw };
}

/** The mode on this branch: the last orchestrate entry wins. */
export function modeFromEntries(entries: readonly Entry[]): Mode {
  let mode: Mode = { kind: "off" };
  for (const entry of entries) {
    if (entry.type !== "custom" || entry.customType !== ENTRY_TYPE) continue;
    const data = entry.data as Partial<{ name: string; path: string; off: boolean }> | undefined;
    if (data?.off) mode = { kind: "off" };
    else if (typeof data?.name === "string" && typeof data?.path === "string") {
      mode = { kind: "on", name: data.name, path: data.path };
    }
  }
  return mode;
}

/** Runs on this branch, by run ID; later entries update earlier ones. */
export function runsFromEntries(entries: readonly Entry[]): Map<string, RunRecord> {
  const runs = new Map<string, RunRecord>();
  for (const entry of entries) {
    if (entry.type !== "custom" || entry.customType !== RUN_ENTRY_TYPE) continue;
    const data = entry.data as Partial<RunRecord> | undefined;
    if (typeof data?.runId !== "string") continue;
    const merged = { ...runs.get(data.runId), ...data } as RunRecord;
    if (typeof merged.taskId === "string" && typeof merged.status === "string") {
      runs.set(data.runId, merged);
    }
  }
  return runs;
}

/** pi-subagents' completion status, as a RunStatus. */
export function completionStatus(payload: { status?: unknown; success?: unknown }): RunStatus {
  const status = payload.status;
  if (status === "completed" || status === "failed" || status === "paused" || status === "stopped") {
    return status;
  }
  if (status === "complete") return "completed";
  return payload.success === false ? "failed" : "completed";
}

/** The latest run of a task, so a follow-up continues the newest work. */
export function latestRunOf(runs: ReadonlyMap<string, RunRecord>, taskId: string): RunRecord | undefined {
  let latest: RunRecord | undefined;
  for (const run of runs.values()) {
    if (run.taskId === taskId && (!latest || run.started >= latest.started)) latest = run;
  }
  return latest;
}

const cell = (text: string) => text.replace(/\|/g, "\\|").replace(/\n/g, " ");

/** The Runs table, oldest first. */
export function renderRuns(runs: Iterable<RunRecord>): string {
  const rows = [...runs].sort((a, b) => a.started.localeCompare(b.started));
  if (rows.length === 0) return "_No runs yet. pi-orchestrate keeps this table; don't edit it._\n";
  const lines = [
    "_pi-orchestrate keeps this table; don't edit it._",
    "",
    "| Task | Title | Agent | Run | Status | Started | Finished |",
    "|---|---|---|---|---|---|---|",
    ...rows.map((r) =>
      `| ${cell(r.taskId)} | ${cell(r.title)} | ${cell(r.agent)} | \`${r.runId}\`${
        r.continues ? ` (continues \`${r.continues}\`)` : ""
      } | ${r.status} | ${r.started} | ${r.finished ?? ""} |`,
    ),
  ];
  return `${lines.join("\n")}\n`;
}

/** The document with one `## heading` section's body replaced, or appended if missing. */
export function replaceSection(doc: string, heading: string, body: string): string {
  const lines = doc.split("\n");
  const start = lines.findIndex((l) => l.trim() === `## ${heading}`);
  if (start === -1) return `${doc.replace(/\n*$/, "\n")}\n## ${heading}\n\n${body}`;
  let end = lines.findIndex((l, i) => i > start && /^#{1,2} /.test(l));
  if (end === -1) end = lines.length;
  const tail = lines.slice(end).join("\n");
  return `${lines.slice(0, start + 1).join("\n")}\n\n${body}${tail ? `\n${tail}` : ""}`;
}

/** subagent tool actions that don't launch work; launches go through dispatch. */
const MANAGEMENT = new Set([
  "status", "reply", "steer", "stop", "interrupt", "wait", "guide", "list", "get",
  "models", "children.list", "doctor",
]);

/**
 * Why a tool call must be refused in orchestrator mode, or undefined to allow
 * it. `target` is the call's resolved, real path; `input` its raw arguments. Pure.
 */
export function refusal(
  toolName: string,
  target: string | undefined,
  tracker: string,
  input: unknown,
): string | undefined {
  if (toolName === "subagent") {
    const raw = (input ?? {}) as { args?: unknown; action?: unknown };
    const params = (raw.args && typeof raw.args === "object" ? raw.args : raw) as { action?: unknown };
    const action = params.action;
    if (typeof action === "string" && MANAGEMENT.has(action)) return undefined;
    if (action === "resume") {
      return "Orchestrator mode: continue a task's worker with the follow_up tool, so its new run is tracked.";
    }
    if (action === undefined && Object.keys(params).length === 0) return undefined; // the guide
    return "Orchestrator mode: launch workers with the dispatch tool, one task each, so they open as tracked workers. The subagent tool is for status, reply, steer and stop.";
  }
  if (toolName === "write" && target === tracker) {
    return "Orchestrator mode: change the tracker with edit, not write, so the Runs table pi-orchestrate keeps isn't overwritten.";
  }
  if ((toolName === "write" || toolName === "edit") && target !== tracker) {
    return `Orchestrator mode: the only file you change is the tracker (${tracker}). Delegate this change to a worker with dispatch. If the user explicitly asked you to do it yourself, ask them to run /orchestrate off first.`;
  }
  return undefined;
}

/** What every worker is told to finish with, so results feed the tracker. */
export const REPORT_REQUEST = `

When you finish, end with a short report: what you changed (and the PR or branch, if any), how you verified it, findings that later work should know about, and follow-up tasks you suggest. If you need a decision, ask with contact_supervisor instead of guessing. You may be asked to continue this task later, for example to address review comments.`;

/** The parameters for pi-subagents' RPC spawn. Pure. */
export function spawnParams(input: {
  agent: string;
  brief: string;
  cwd: string;
  inRex: boolean;
}): Record<string, unknown> {
  return {
    agent: input.agent,
    task: `${input.brief.trim()}${REPORT_REQUEST}`,
    cwd: input.cwd,
    async: true,
    // Flat, not under options: RPC params go to the executor as-is.
    ...(input.inRex ? { machine: "local" } : {}),
  };
}

const GOAL_UNSET = "_Not set yet._";

/** One `## heading` section's body, trimmed; undefined if missing. Pure. */
export function sectionBody(doc: string, heading: string): string | undefined {
  const lines = doc.split("\n");
  const start = lines.findIndex((l) => l.trim() === `## ${heading}`);
  if (start === -1) return undefined;
  let end = lines.findIndex((l, i) => i > start && /^#{1,2} /.test(l));
  if (end === -1) end = lines.length;
  return lines.slice(start + 1, end).join("\n").trim();
}

/** Why the tracker isn't ready to dispatch a task, or undefined. Pure. */
export function dispatchGap(doc: string, taskId: string): string | undefined {
  const goal = sectionBody(doc, "Goal");
  if (!goal || goal === GOAL_UNSET) {
    return "Write the goal in the tracker's Goal section first, then dispatch.";
  }
  const tasks = sectionBody(doc, "Tasks") ?? "";
  const id = taskId.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  if (!new RegExp(`(^|[^A-Za-z0-9])${id}([^A-Za-z0-9]|$)`).test(tasks)) {
    return `Add ${taskId} to the tracker's Tasks section first, then dispatch it.`;
  }
  return undefined;
}

/** Where a task's worktree lives: next to the tracker, so it's git-ignored too. Pure. */
export function worktreePath(root: string, name: string, taskId: string): string {
  return `${root.replace(/\/+$/, "")}/${DIR}/${name}/${slugify(taskId) || "task"}`;
}

/** The task's branch: <orchestration>/<task>-<title>. Pure. */
export function branchName(name: string, taskId: string, title: string): string {
  const leaf = [slugify(taskId), slugify(title)].filter(Boolean).join("-").slice(0, 60).replace(/-+$/, "");
  return `${name}/${leaf || "task"}`;
}

/** What a worker is told about where it works. Pure. */
export function worktreeNote(worktree: string, branch: string): string {
  return `You work in the git worktree ${worktree}, on branch ${branch}, made for this task from the main checkout's HEAD. Stay in it: other workers have their own worktrees. Commit your work on this branch; push and open a PR when the task calls for it.\n\n`;
}

/**
 * Why a task's worktree can't be removed safely, from `git status --porcelain`,
 * or undefined. Commits are safe: closing keeps the branch. Pure.
 */
export function worktreeRisk(status: string): string | undefined {
  const dirty = status.split("\n").filter((l) => l.trim()).length;
  return dirty ? `${dirty} uncommitted change${dirty === 1 ? "" : "s"}` : undefined;
}

const MAX_CARRIED = 20_000;
const clip = (text: string) =>
  text.length <= MAX_CARRIED ? text.trim() : `${text.slice(0, MAX_CARRIED).trim()}\n[...truncated]`;

/** Where pi-subagents keeps a run's brief, report and transcript. Pure. */
export function artifactPaths(sessionDir: string, runId: string, agent: string) {
  const base = `${sessionDir.replace(/\/+$/, "")}/subagent-artifacts/${runId}_${agent}`;
  return { input: `${base}_input.md`, output: `${base}_output.md`, transcript: `${base}_transcript.jsonl` };
}

/**
 * The brief for a worker that continues a finished one: pi-subagents can't
 * resume a worker that ran in a Rex tab, so the new one gets the earlier
 * brief, report and transcript path. Pure.
 */
export function followUpBrief(input: {
  taskId: string;
  title: string;
  message: string;
  earlierBrief?: string;
  earlierReport?: string;
  transcriptPath: string;
}): string {
  const parts = [
    `You are continuing task ${input.taskId} (${input.title}). An earlier worker did the first part; its brief and final report follow. Its full transcript is at ${input.transcriptPath} (JSONL) if you need details. Pick up from where it left off, for example on the same branch or PR.`,
    `## Earlier brief\n\n${input.earlierBrief ? clip(input.earlierBrief) : "_Not available._"}`,
    `## Earlier report\n\n${input.earlierReport ? clip(input.earlierReport) : "_Not available._"}`,
    `## What to do now\n\n${input.message.trim()}`,
  ];
  return parts.join("\n\n");
}

/** A Rex tab, as `rex window ls --json` lists it. */
export interface Tab {
  readonly window_id: string;
  readonly label?: string;
}

/** Rex tabs from `rex window ls --json` output. Pure. */
export function parseTabs(stdout: string): Tab[] {
  try {
    const parsed = JSON.parse(stdout) as unknown;
    const list = Array.isArray(parsed) ? parsed : ((parsed as { windows?: unknown[] }).windows ?? []);
    return list.filter((w): w is Tab => typeof (w as Tab)?.window_id === "string");
  } catch {
    return [];
  }
}

/** The worker tab pi-subagents opened since `before`, if exactly one did. Pure. */
export function newWorkerTab(before: readonly Tab[], after: readonly Tab[]): Tab | undefined {
  const known = new Set(before.map((t) => t.window_id));
  const fresh = after.filter((t) => !known.has(t.window_id) && t.label?.startsWith("subagent-"));
  return fresh.length === 1 ? fresh[0] : undefined;
}

export function skeleton(name: string, today: string): string {
  return `# Orchestration: ${name}

## Goal

${GOAL_UNSET}

## Tasks

## Findings

## Decisions

## Log

- ${today}: Started.

## ${RUNS_HEADING}

${renderRuns([])}`;
}

/** The system prompt section for an active orchestration. */
export function instructions(mode: { name: string; path: string }, inRex: boolean): string {
  const where = inRex ? "in its own background Rex tab" : "in the background";
  return `You are coordinating the orchestration "${mode.name}". Its tracker is \`${mode.path}\` (ignored by git). The tracker, not your memory, is the record: read it before planning if you haven't yet this session, and keep it current with the edit tool.

Your role is to plan, delegate and integrate, not to implement. The tracker is the only file you change; edits to other files are refused. Every change to the project, however small, goes to a worker, and so does any investigation or review that takes more than a quick look. You may read files to plan and answer questions.

Tracker sections you keep:
- Goal: one paragraph, agreed with the user.
- Tasks: one line each with an ID (T1, T2, ...), a status (pending, running, done, blocked, dropped), and what it waits on.
- Findings: facts that workers discovered and later work depends on, with the task each came from.
- Decisions: choices made, and who made them.
- Log: one dated line per change of plan.
The ${RUNS_HEADING} section is kept by pi-orchestrate: which worker runs each task, and their status. Don't edit it.

Working with the user:
- This is a conversation about what's done, what's in progress, and what to start next. Start a worker only when the user has said to start that task; otherwise propose what could start and wait.
- When the user brings new work, add it to the tracker as tasks, say which could run in parallel and which depend on others, and ask what to start.

Workers:
- Before dispatching, write the goal (if it isn't set) and the task to the tracker.
- Start a worker with \`dispatch\`: one task each. It runs as its own Pi ${where}, in its own git worktree and branch (\`<orchestration>/<task>-<title>\`), so parallel workers don't collide. The subagent tool can't launch work in this mode; use it only for status, reply, steer and stop.
- A worker starts with fresh context, so its brief must stand alone: the goal, the relevant files and findings, constraints, and what done means. dispatch adds where it works and the request for a final report.
- A finished worker's tab stays open, and the user may continue with it there directly, for example on review comments. You don't see that conversation: when the user mentions it, update the tracker from what they tell you, or check the task's branch or PR.
- To have a fresh worker continue a task (for example on review comments), use \`follow_up\`. It works in the task's worktree and gets the earlier worker's brief, report and transcript.
- When the user is done with a task, use \`close_worker\`: it closes the tab and removes the worktree, keeping the branch. It refuses if the worktree has uncommitted changes; tell the user what's there and close with \`force\` only if they say so.
- Don't poll or sleep: a finished worker wakes you.

When a worker finishes:
- Read its result and update the tracker: the task's status, findings, new tasks from its suggestions (skip duplicates), and a log line if the plan changed.
- Tell the user briefly what finished, what it found, what is still running, and what could start next. Don't start it yourself.

When a worker asks a question, answer it with \`subagent({ action: "reply" })\` if the goal and decisions in the tracker settle it. Otherwise ask the user, then record the decision.`;
}
