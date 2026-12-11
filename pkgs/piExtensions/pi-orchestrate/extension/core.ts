import { createHash } from "node:crypto";

/**
 * Pure core of pi-orchestrate: names and paths, recorded state, the tracker,
 * worker inboxes, reading worker sessions, what to refuse, and the prompts.
 * No I/O here; index.ts does the file system, git, Rex, and Pi.
 */

// ---------------------------------------------------------------- names, paths

export const DIR = ".pi/orchestrations";
export const WORKERS_HEADING = "Workers";
export const RULES_HEADING = "Worker rules";
const GOAL_UNSET = "_Not set yet._";

/** A file-safe name: lowercase words joined by hyphens, or "" if none. */
export function slugify(raw: string): string {
  return raw
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 64);
}

const trim = (path: string) => path.replace(/\/+$/, "");

export function trackerPath(home: string, name: string): string {
  return `${trim(home)}/${DIR}/${name}.md`;
}

export function lockPath(home: string, name: string): string {
  return `${trim(home)}/${DIR}/${name}.lock`;
}

/** Where workers put output too long for a reply; outside every worktree, so closing a task keeps it. */
export function notesPath(home: string, name: string): string {
  return `${trim(home)}/${DIR}/${name}/notes`;
}

/** A home repo's folder under the worktree root: its folder name, plus a hash of its path so two repos never share one. */
export function homeKey(home: string): string {
  const path = trim(home);
  const hash = createHash("sha1").update(path).digest("hex").slice(0, 8);
  return `${slugify(path.split("/").pop() ?? "") || "repo"}-${hash}`;
}

/**
 * A task's worktree: <root>/<home>/<orchestration>/<task>. The root is outside
 * every repo, so no repo's tools (test runners, linters, editors) walk into
 * another task's checkout.
 */
export function worktreePath(root: string, home: string, name: string, taskId: string): string {
  return `${trim(root)}/${homeKey(home)}/${name}/${slugify(taskId) || "task"}`;
}

/** Where the coordinator writes a task's messages for its worker. */
export function inboxPath(worktree: string): string {
  return `${trim(worktree)}.inbox.jsonl`;
}

/** The task's branch: <orchestration>/<task>-<title>. */
export function branchName(name: string, taskId: string, title: string): string {
  const leaf = [slugify(taskId), slugify(title)].filter(Boolean).join("-").slice(0, 60).replace(/-+$/, "");
  return `${name}/${leaf || "task"}`;
}

/**
 * The worker's Pi session ID: a name-based UUID (v5 layout) of its worktree
 * path, which names the home repo, orchestration and task. It is predictable,
 * so the session can always be found and reopened, and a UUID, so Rex's
 * built-in rule trusts the `pi --session <uuid>` Pi reports for resuming it
 * after a restart.
 */
export function workerSessionId(worktree: string): string {
  const bytes = createHash("sha1").update(`pi-orchestrate\0${trim(worktree)}`).digest();
  bytes[6] = (bytes[6] & 0x0f) | 0x50;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = bytes.subarray(0, 16).toString("hex");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

/** Pi's session folder name for a working directory (docs/session-format.md). */
export function sessionDirName(cwd: string): string {
  return `--${cwd.replace(/^[/\\]/, "").replace(/[/\\:]/g, "-")}--`;
}

/**
 * The worktree a Pi is the worker of, from its directory and session ID;
 * undefined for any other Pi (one the user started in a worktree by hand, say).
 */
export function workerIdentity(root: string, cwd: string, sessionId: string): { worktree: string } | undefined {
  const worktree = trim(cwd);
  const prefix = `${trim(root)}/`;
  if (!worktree.startsWith(prefix) || worktree.slice(prefix.length).split("/").length !== 3) return undefined;
  return workerSessionId(worktree) === sessionId ? { worktree } : undefined;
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

// ---------------------------------------------------------------- recorded state

/** The coordinator's mode: on for one orchestration, or off. */
export type Mode =
  | { readonly kind: "on"; readonly name: string; readonly home: string; readonly path: string }
  | { readonly kind: "off" };

/** A task's worker: a Pi in a Rex tab, in the task's worktree. Lives until the task is closed. */
export interface WorkerRecord {
  readonly taskId: string;
  readonly title: string;
  readonly repo: string;
  readonly worktree: string;
  readonly branch: string;
  readonly base: string;
  readonly sessionId: string;
  readonly started: string;
  /** The worker's model (`provider/id` or a pi --model pattern); default the coordinator's. */
  readonly model?: string;
  readonly windowId?: string;
  readonly blockId?: string;
  readonly closed?: string;
  /** The last worker session entry the coordinator has read. */
  readonly cursor?: string;
  /** The last inbox message the coordinator sent. */
  readonly sent?: number;
}

export const MODE_ENTRY = "orchestrate";
export const WORKER_ENTRY = "orchestrate-worker";
/** In a worker's session: an inbox message it delivered. */
export const DELIVERED_ENTRY = "orchestrate-delivered";

type Entry = { type: string; customType?: string; data?: unknown };
const customs = (entries: readonly Entry[], type: string) =>
  entries.filter((e) => e.type === "custom" && e.customType === type).map((e) => e.data);

/** The mode on this branch: the last mode entry wins. */
export function modeFromEntries(entries: readonly Entry[]): Mode {
  let mode: Mode = { kind: "off" };
  for (const raw of customs(entries, MODE_ENTRY)) {
    const data = raw as Partial<{ name: string; home: string; path: string; off: boolean }> | undefined;
    if (data?.off) mode = { kind: "off" };
    else if (typeof data?.name === "string" && typeof data.path === "string" && typeof data.home === "string") {
      mode = { kind: "on", name: data.name, home: data.home, path: data.path };
    }
  }
  return mode;
}

/** Workers on this branch, by task; later entries update earlier ones. */
export function workersFromEntries(entries: readonly Entry[]): Map<string, WorkerRecord> {
  const workers = new Map<string, WorkerRecord>();
  for (const raw of customs(entries, WORKER_ENTRY)) {
    const data = raw as Partial<WorkerRecord> | undefined;
    if (typeof data?.taskId !== "string") continue;
    const merged = { ...workers.get(data.taskId), ...data } as WorkerRecord;
    if (typeof merged.worktree === "string" && typeof merged.sessionId === "string") workers.set(data.taskId, merged);
  }
  return workers;
}

/** The inbox sequence numbers a worker has delivered, from its own session. */
export function deliveredFromEntries(entries: readonly Entry[]): Set<number> {
  const seqs = new Set<number>();
  for (const raw of customs(entries, DELIVERED_ENTRY)) {
    const seq = (raw as { seq?: unknown } | undefined)?.seq;
    if (typeof seq === "number") seqs.add(seq);
  }
  return seqs;
}

// ---------------------------------------------------------------- inbox

/** A message from the coordinator to a worker: its brief, then steering. */
export interface InboxMessage {
  readonly seq: number;
  readonly kind: "brief" | "message";
  readonly text: string;
}

export function inboxLine(message: InboxMessage): string {
  return `${JSON.stringify(message)}\n`;
}

/** Complete inbox lines, in order; a line still being written is skipped. */
export function parseInbox(text: string): InboxMessage[] {
  const lines = text.split("\n");
  if (!text.endsWith("\n")) lines.pop();
  return lines.flatMap((line) => {
    try {
      const m = JSON.parse(line) as Partial<InboxMessage>;
      return typeof m.seq === "number" && typeof m.text === "string" && (m.kind === "brief" || m.kind === "message")
        ? [m as InboxMessage]
        : [];
    } catch {
      return [];
    }
  });
}

export function nextSeq(messages: readonly InboxMessage[]): number {
  return messages.reduce((max, m) => Math.max(max, m.seq), 0) + 1;
}

/** Inbox messages a worker hasn't delivered yet, oldest first. */
export function undelivered(messages: readonly InboxMessage[], delivered: ReadonlySet<number>): InboxMessage[] {
  return messages.filter((m) => !delivered.has(m.seq)).sort((a, b) => a.seq - b.seq);
}

/** How the coordinator's messages appear in the worker, so both you and it can tell them apart. */
export function inboundText(message: InboxMessage): string {
  return message.kind === "brief" ? message.text : `[Coordinator] ${message.text}`;
}

// ---------------------------------------------------------------- worker sessions

interface SessionLine {
  type?: string;
  id?: string;
  parentId?: string | null;
  customType?: string;
  data?: { seq?: unknown };
  message?: { role?: string; content?: unknown; stopReason?: string | null };
}

/** Complete JSONL lines of a session file; a line still being written is skipped. */
export function parseSession(text: string): SessionLine[] {
  const lines = text.split("\n");
  if (!text.endsWith("\n")) lines.pop();
  return lines.flatMap((line) => {
    try {
      return line.trim() ? [JSON.parse(line) as SessionLine] : [];
    } catch {
      return [];
    }
  });
}

/** The active branch: from the newest entry back to the root, oldest first. */
export function activeBranch(lines: readonly SessionLine[]): SessionLine[] {
  const byId = new Map(lines.filter((l) => l.id).map((l) => [l.id!, l]));
  const leaf = [...lines].reverse().find((l) => l.id);
  const branch: SessionLine[] = [];
  for (let at = leaf; at; at = at.parentId ? byId.get(at.parentId) : undefined) {
    branch.push(at);
    if (branch.length > byId.size) break; // a cycle: stop rather than loop
  }
  return branch.reverse();
}

const textOf = (content: unknown): string =>
  typeof content === "string"
    ? content
    : Array.isArray(content)
      ? content
          .filter((b): b is { type: string; text: string } => b?.type === "text" && typeof b.text === "string")
          .map((b) => b.text)
          .join("\n")
      : "";

/** One finished worker turn: what prompted it, and the worker's answer. */
export interface Turn {
  readonly prompt: string;
  readonly answer: string;
  /** Prompted by the coordinator (brief or message), rather than typed in the tab. */
  readonly fromCoordinator: boolean;
  /** The entry that ends the turn: the new cursor. */
  readonly endId: string;
}

/**
 * Finished turns after `cursor` on the active branch. A turn is finished when
 * an assistant message ends without a tool call; a turn still running is left
 * for later. A cursor not on the branch (the worker navigated its tree) reads
 * the whole branch again. Pure.
 */
export function finishedTurns(branch: readonly SessionLine[], cursor: string | undefined): Turn[] {
  const start = cursor ? branch.findIndex((l) => l.id === cursor) + 1 : 0;
  const turns: Turn[] = [];
  let prompt: string | undefined;
  let fromCoordinator = false;
  let delivered = false;
  for (const line of branch.slice(start)) {
    if (line.type === "custom" && line.customType === DELIVERED_ENTRY) {
      delivered = true;
      continue;
    }
    const message = line.type === "message" ? line.message : undefined;
    if (!message) continue;
    if (message.role === "user") {
      prompt = textOf(message.content);
      fromCoordinator = delivered;
      delivered = false;
    } else if (message.role === "assistant" && message.stopReason && message.stopReason !== "toolUse") {
      const answer = textOf(message.content).trim();
      if (prompt !== undefined && line.id) turns.push({ prompt, answer, fromCoordinator, endId: line.id });
      prompt = undefined;
    }
  }
  return turns;
}

const MAX_REPORT = 6000;
const clip = (text: string, max: number) =>
  text.length <= max ? text : `${text.slice(0, max).trimEnd()}\n[...truncated; the worker's session has the rest]`;

/** The coordinator's message for a task's new turns. Pure. */
export function reportText(taskId: string, title: string, turns: readonly Turn[]): string {
  const parts = turns.map((t) => {
    const who = t.fromCoordinator ? "After your message" : "In its tab, the user said";
    const said = t.fromCoordinator ? "" : `: "${clip(t.prompt.trim(), 500)}"`;
    return `${who}${said}, the worker replied:\n\n${clip(t.answer || "(no text)", MAX_REPORT)}`;
  });
  return `Worker update for ${taskId} (${title}):\n\n${parts.join("\n\n---\n\n")}`;
}

// ---------------------------------------------------------------- tracker

/** One `## heading` section's body, trimmed; undefined if missing. */
export function sectionBody(doc: string, heading: string): string | undefined {
  const lines = doc.split("\n");
  const start = lines.findIndex((l) => l.trim() === `## ${heading}`);
  if (start === -1) return undefined;
  let end = lines.findIndex((l, i) => i > start && /^#{1,2} /.test(l));
  if (end === -1) end = lines.length;
  return lines.slice(start + 1, end).join("\n").trim();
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

// ---------------------------------------------------------------- worker models

export const THINKING_LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"] as const;

export interface ModelRef {
  readonly provider: string;
  readonly id: string;
}

export type ModelChoice = { readonly ok: true; readonly spec: string } | { readonly ok: false; readonly error: string };

const modelKey = (m: ModelRef) => `${m.provider}/${m.id}`;

/**
 * Resolves a dispatch `model` to an exact `provider/id[:thinking]` among the
 * models this Pi can use. A bare ID is accepted when one provider offers it.
 * `suggested` (the session's scoped models, if any) is listed first on error.
 */
export function resolveModel(
  raw: string,
  available: readonly ModelRef[],
  suggested: readonly ModelRef[] = [],
): ModelChoice {
  const listing = () => {
    const preferred = suggested.length ? suggested : available;
    const keys = [...new Set(preferred.map(modelKey))];
    const shown = keys.slice(0, 40).join(", ");
    const more = keys.length > 40 ? `, and ${keys.length - 40} more` : "";
    return keys.length ? ` ${suggested.length ? "Scoped models" : "Available models"}: ${shown}${more}.` : " No models are available.";
  };
  const spec = raw.trim();
  let name = spec;
  let thinking = "";
  const colon = spec.lastIndexOf(":");
  const whole = available.some((m) => modelKey(m) === spec || m.id === spec);
  if (!whole && colon > 0 && (THINKING_LEVELS as readonly string[]).includes(spec.slice(colon + 1))) {
    name = spec.slice(0, colon);
    thinking = spec.slice(colon);
  }
  if (!name) return { ok: false, error: `Give the model as provider/id.${listing()}` };

  const exact = available.find((m) => modelKey(m) === name);
  if (exact) return { ok: true, spec: modelKey(exact) + thinking };
  const byId = available.filter((m) => m.id === name);
  const providers = [...new Set(byId.map((m) => m.provider))];
  if (providers.length === 1) return { ok: true, spec: modelKey(byId[0]) + thinking };
  if (providers.length > 1) {
    return { ok: false, error: `"${name}" is offered by ${providers.join(", ")}; give it as provider/id.` };
  }
  return { ok: false, error: `"${name}" isn't a model this Pi can use. Omit model to use yours.${listing()}` };
}

/** Why the tracker isn't ready to dispatch a task, or undefined. */
export function dispatchGap(doc: string, taskId: string): string | undefined {
  const goal = sectionBody(doc, "Goal");
  if (!goal || goal === GOAL_UNSET) return "Write the goal in the tracker's Goal section first, then dispatch.";
  const tasks = sectionBody(doc, "Tasks") ?? "";
  const id = taskId.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  if (!new RegExp(`(^|[^A-Za-z0-9])${id}([^A-Za-z0-9]|$)`).test(tasks)) {
    return `Add ${taskId} to the tracker's Tasks section first, then dispatch it.`;
  }
  return undefined;
}

/** What Rex says a worker's Pi is doing; "gone" when its tab no longer exists. */
export type Liveness = "working" | "blocked" | "idle" | "done" | "error" | "gone" | "closed" | "unknown";

const cell = (text: string) => text.replace(/\|/g, "\\|").replace(/\n/g, " ");

/** The Workers table, in dispatch order. */
export function renderWorkers(rows: Iterable<{ worker: WorkerRecord; liveness: Liveness }>): string {
  const sorted = [...rows].sort((a, b) => a.worker.started.localeCompare(b.worker.started));
  const note = "_pi-orchestrate keeps this table; don't edit it._";
  if (sorted.length === 0) return `${note}\n`;
  return `${[
    note,
    "",
    "| Task | Title | Repo | Branch | Worker | Started |",
    "|---|---|---|---|---|---|",
    ...sorted.map(({ worker: w, liveness }) =>
      `| ${cell(w.taskId)} | ${cell(w.title)} | ${cell(w.repo)} | \`${cell(w.branch)}\` | ${liveness} | ${w.started} |`,
    ),
  ].join("\n")}\n`;
}

/**
 * The rules a task's worker gets with its brief: the Worker rules section's
 * general part, then the part under a `### <repo>` heading naming the task's
 * repo by path or folder name. Undefined when there are none.
 */
export function workerRules(doc: string, repo: string): string | undefined {
  const body = sectionBody(doc, RULES_HEADING);
  if (!body) return undefined;
  const path = trim(repo);
  const names = new Set([path, path.split("/").pop() ?? ""]);
  const kept: string[] = [];
  let keep = true;
  for (const line of body.split("\n")) {
    const heading = line.match(/^### +(.*?)\s*$/);
    if (heading) keep = names.has(trim(heading[1].replace(/`/g, "")));
    else if (keep) kept.push(line);
  }
  return kept.join("\n").replace(/\n{3,}/g, "\n\n").trim() || undefined;
}

export function skeleton(name: string, home: string, today: string): string {
  return `# Orchestration: ${name}

## Goal

${GOAL_UNSET}

## Repos

- ${home} (home)

## ${RULES_HEADING}

## Tasks

## Findings

## Decisions

## Log

- ${today}: Started.

## ${WORKERS_HEADING}

${renderWorkers([])}`;
}

/** Why removing a worktree would lose work, from `git status --porcelain`; commits are safe (the branch is kept). */
export function worktreeRisk(status: string): string | undefined {
  const dirty = status.split("\n").filter((l) => l.trim()).length;
  return dirty ? `${dirty} uncommitted change${dirty === 1 ? "" : "s"}` : undefined;
}

// ---------------------------------------------------------------- Rex

/** A Rex tab, as `rex window ls --json` lists it. */
export interface Tab {
  readonly window_id: string;
  readonly label?: string;
}

export function parseTabs(stdout: string): Tab[] {
  try {
    const parsed = JSON.parse(stdout) as unknown;
    const list = Array.isArray(parsed) ? parsed : ((parsed as { windows?: unknown[] }).windows ?? []);
    return list.filter((w): w is Tab => typeof (w as Tab)?.window_id === "string");
  } catch {
    return [];
  }
}

/** Rex's program status records for a Pi, as liveness. */
export function livenessFromStatus(stdout: string): Liveness {
  try {
    const records = (JSON.parse(stdout) as { records?: { state?: string; effective_app?: string }[] }).records ?? [];
    const state = records.find((r) => r.effective_app === "pi")?.state ?? records[0]?.state;
    return state === "working" || state === "blocked" || state === "idle" || state === "done" || state === "error"
      ? state
      : "unknown";
  } catch {
    return "unknown";
  }
}

/** What the coordinator acts on from `rex events --json`. */
export type RexEvent =
  | { readonly kind: "status"; readonly blockId: string; readonly state: Liveness; readonly msg?: string }
  | { readonly kind: "status_removed"; readonly blockId: string }
  | { readonly kind: "closed"; readonly blockId?: string; readonly windowId?: string };

const STATES: ReadonlySet<string> = new Set(["working", "blocked", "idle", "done", "error"]);

/**
 * One line of `rex events -s <session> --json`, or undefined for events the
 * coordinator ignores. Only a terminal's root status record counts: that's
 * the one Pi reports.
 */
export function parseRexEvent(line: string): RexEvent | undefined {
  type Inner = { type?: string; payload?: Record<string, unknown> };
  let event: Inner | undefined;
  try {
    const outer = JSON.parse(line) as { type?: string; payload?: { event?: Inner } };
    event = outer.type === "session_event" ? outer.payload?.event : undefined;
  } catch {
    return undefined;
  }
  const p = event?.payload ?? {};
  const str = (v: unknown) => (typeof v === "string" ? v : undefined);
  switch (event?.type) {
    case "window_closed":
      return str(p.window_id) ? { kind: "closed", windowId: str(p.window_id) } : undefined;
    case "block_closed":
      return str(p.block_id) ? { kind: "closed", blockId: str(p.block_id) } : undefined;
    case "block_event": {
      const blockId = str(p.block_id);
      const inner = (p.payload ?? {}) as { id?: unknown; ids?: unknown; record?: { state?: unknown; msg?: unknown } };
      if (!blockId) return undefined;
      if (p.name === "program_status_changed" && (inner.id ?? "") === "") {
        const state = str(inner.record?.state);
        if (!state || !STATES.has(state)) return undefined;
        const msg = str(inner.record?.msg);
        return { kind: "status", blockId, state: state as Liveness, ...(msg ? { msg } : {}) };
      }
      if (p.name === "program_status_removed" && Array.isArray(inner.ids) && inner.ids.includes("")) {
        return { kind: "status_removed", blockId };
      }
      return undefined;
    }
    default:
      return undefined;
  }
}

/** The coordinator's notice that a worker waits for the user in its tab. */
export function blockedText(taskId: string, title: string, msg: string | undefined): string {
  return `${taskId} (${title}) is waiting for the user in its tab${msg ? `: ${msg}` : "."}`;
}

// ---------------------------------------------------------------- refusals

/** subagent tool actions allowed in orchestrator mode (it may still use subagents for quick help). */
const EDIT_TOOLS = new Set(["write", "edit"]);

/**
 * Why a tool call must be refused in orchestrator mode, or undefined to allow
 * it. `target` is the call's resolved, real path.
 */
export function refusal(toolName: string, target: string | undefined, tracker: string): string | undefined {
  if (!EDIT_TOOLS.has(toolName)) return undefined;
  if (target === tracker) {
    return toolName === "write"
      ? "Orchestrator mode: change the tracker with edit, not write, so the Workers table pi-orchestrate keeps isn't overwritten."
      : undefined;
  }
  return `Orchestrator mode: the only file you change is the tracker (${tracker}). Delegate this change to a worker with dispatch. If the user explicitly asked you to do it yourself, ask them to run /orchestrate off first.`;
}

// ---------------------------------------------------------------- prompts

/** The worker's first message: where it works, its task, and how to report. */
export function briefText(input: {
  name: string;
  taskId: string;
  title: string;
  brief: string;
  worktree: string;
  branch: string;
  base: string;
  notes: string;
  rules?: string;
}): string {
  const rules = input.rules ? `\n\nRules for every worker in this orchestration:\n\n${input.rules}` : "";
  // The task comes first: a router (pi-auto-router) classifies the start of this message.
  return `${input.brief.trim()}

---

You are the worker for task ${input.taskId} (${input.title}) of the orchestration "${input.name}". A coordinator in another Rex tab planned it; the user may also talk to you here directly.

You work in the git worktree ${input.worktree}, on branch ${input.branch}, made from ${input.base}. Stay in it: other workers have their own. Commit your work on this branch; push and open a PR when the task calls for it. Push it with \`git push -u origin ${input.branch}:${input.branch}\`, never a bare \`git push\`.

When you finish a piece of work, end your reply with a short report: what you changed, the PR or branch and its state, how you verified it, findings later work should know about, and follow-up tasks you suggest. The coordinator reads your replies, but only their first few thousand characters. Write anything longer than a page (findings, a design, a test plan) to a file in ${input.notes}, named ${slugify(input.taskId) || "task"}-<topic>.md, and give its path in your report. That folder is outside your worktree and is kept when the task is closed. Messages from the coordinator start with "[Coordinator]". If you need a decision, ask in your reply and stop.${rules}`;
}

/** The system prompt section for an active orchestration. */
export function instructions(mode: { name: string; path: string; notes: string }): string {
  return `You are coordinating the orchestration "${mode.name}". Its tracker is \`${mode.path}\` (ignored by git). The tracker, not your memory, is the record: read it before planning if you haven't yet this session, and keep it current with the edit tool.

Your role is to plan, delegate and integrate, not to implement. The tracker is the only file you change. The write and edit tools refuse other files, and the same rule holds for every other way of changing one: no shell redirection, \`sed -i\`, scripts, or git commands that change a repo. Every change to a project, however small, goes to a worker. Use the shell to read, to query (git log, gh pr view), and for things that aren't project files, such as filing a ticket the user asked for.

Tracker sections you keep:
- Goal: one paragraph, agreed with the user.
- Repos: the repositories this orchestration touches, by path. Each task is in exactly one repo; work across repos is separate tasks, usually dependent.
- ${RULES_HEADING}: what every worker must know that isn't in the code: how to build and test, locks or limits on shared resources, push and PR conventions, what not to touch. dispatch adds this section to each brief, so write it for the worker. Rules for one repo go under a \`### <repo folder name>\` heading and reach only that repo's workers. When a worker trips over something a rule would have prevented, add the rule.
- Tasks: one line each with an ID (T1, T2, ...), its repo if not the home repo, a status, and what it waits on. Statuses: pending, running, in review (a PR is open), done (merged, or finished without a PR), blocked, dropped.
- Findings: facts that workers discovered and later work depends on, with the task each came from.
- Decisions: choices made, and who made them.
- Log: one dated line per change of plan.
The ${WORKERS_HEADING} section is kept by pi-orchestrate. Don't edit it.

Working with the user:
- This is a conversation about what's done, what's in progress, and what to start next. Start a worker only when the user has said to start that task; otherwise propose what could start and wait.
- When the user brings new work, add it to the tracker as tasks, say which could run in parallel and which depend on others, and ask what to start.

Workers:
- Each task gets one worker: its own Pi in a Rex tab, in its own git worktree of the task's repo, on branch \`${mode.name}/<task>-<title>\`. The worker keeps its conversation until the task is closed, and the user may talk to it in its tab.
- Before dispatching, write the goal (if it isn't set) and the task to the tracker. Start the worker with \`dispatch\`. Its brief must stand alone (the worker knows nothing else): the goal, the relevant files and findings, constraints, and what done means. dispatch adds where it works, how to report, and the ${RULES_HEADING} section, so don't repeat those rules in the brief.
- Worker replies reach you cut to their first few thousand characters. Workers put longer output (findings, designs) in \`${mode.notes}\` and give you the path; read the file when you need the detail, and cite it in the tracker.
- Leave dispatch's \`model\` out: workers start on your model, and from a router that routes each worker's own task. Set it only when the user asks for a model, or the ${RULES_HEADING} name one for the repo, and give it as \`provider/id\` (optionally \`:<thinking>\`). Don't pick a model on your own to save cost or add capability; suggest it to the user instead. If dispatch rejects the model, it lists the valid ones.
- A task that depends on another task's unmerged work: pass \`after\` with that task's ID (same repo) so its branch starts from that one, and say so in the brief. Across repos, name the other task's branch or PR in the brief.
- Send a worker more instructions, review comments, or a correction with \`message_worker\`. It reaches a busy worker at its next safe point, and reopens the worker if its tab was closed.
- When the user is done with a task, use \`close_worker\`: it closes the tab and removes the worktree, keeping the branch. It refuses if the worktree has uncommitted changes; tell the user what's there and close with \`force\` only if they say so.
- The subagent tool is still available for quick help in this session (a scout, a review), not for tasks.
- Don't poll or sleep.

Worker updates arrive as messages. Updates from runs you started wake you; conversations the user has in a worker's tab arrive quietly and you see them on your next turn. For each update:
- Update the tracker: the task's status (a PR moves it to in review; merged moves it to done), findings, new tasks from its suggestions (skip duplicates), and a log line if the plan changed.
- Tell the user briefly what changed and what could start next. Don't start it yourself.
- If the worker asked a question: answer it with message_worker when the goal and decisions settle it; otherwise ask the user, then record the decision.

Nothing tells you when a PR merges. When the user says a task is merged or done, check it (\`gh pr view <number> --json state,mergedAt\`) before you mark it done or close its worker, and say so if it doesn't match.`;
}
