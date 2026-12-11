/**
 * Orchestrator mode for pi.
 *
 * `/orchestrate [name]` makes this session the coordinator of a named
 * orchestration, tracked at <home repo>/.pi/orchestrations/<name>.md. Each
 * task gets one worker: a plain Pi in its own Rex tab, in its own git
 * worktree and branch, with a session ID derived from the worktree (a UUID,
 * so Rex resumes it after a restart). Worktrees live outside every repo, in
 * ~/.pi/orchestrations/<home repo>/<name>/<task> (PI_ORCHESTRATE_ROOT
 * overrides the folder), so no repo's tools walk into them. Workers live until
 * the task is closed; the user may talk to them in their tabs.
 *
 * Each brief ends with the tracker's Worker rules section, and names a notes
 * folder, <home repo>/.pi/orchestrations/<name>/notes, for output too long
 * for a reply.
 *
 * Coordinator to worker: messages go to <worktree>.inbox.jsonl; pi-orchestrate
 * in the worker delivers them as user messages (a steer when it's busy) and
 * records each delivery in the worker's session, so none is lost or repeated.
 *
 * Worker to coordinator: the worker's session file is the record. The
 * coordinator reads new finished turns from a cursor saved in its own
 * session and passes them to the model: turns it prompted wake it; turns the
 * user had in the tab arrive quietly.
 *
 * Both directions are event-driven. The coordinator follows `rex events` for
 * its session: a worker's Pi reporting done, idle, or error (OSC 7501) makes
 * it read that worker's session; a worker blocked on a dialog is announced to
 * the user (and to the model on its next turn); status changes and closed
 * tabs refresh the Workers table. A worker watches its inbox file. Slow polls
 * back both up, in case an event is missed.
 *
 * Instructions go in the system prompt, never in a user message, so
 * pi-auto-router still classifies the user's first prompt. Workers start on
 * the coordinator's model, so from a router session each worker's own task is
 * routed; dispatch's `model` (checked against the registry) overrides that and
 * sticks to the worker when it is reopened. `/orchestrate off` ends the mode. PI_ORCHESTRATE_PI overrides the
 * command workers start with (default: pi).
 */
import { type ChildProcess, spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { type FSWatcher, existsSync, realpathSync, watch } from "node:fs";
import { appendFile, mkdir, readFile, readdir, rename, rm, stat, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { createInterface } from "node:readline";
import { basename, dirname, isAbsolute, join, resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import {
  DELIVERED_ENTRY,
  DIR,
  type InboxMessage,
  type Liveness,
  MODE_ENTRY,
  type Mode,
  WORKER_ENTRY,
  WORKERS_HEADING,
  type WorkerRecord,
  type RexEvent,
  activeBranch,
  blockedText,
  branchName,
  briefText,
  deliveredFromEntries,
  dispatchGap,
  finishedTurns,
  inboundText,
  inboxLine,
  inboxPath,
  instructions,
  resolveModel,
  livenessFromStatus,
  lockPath,
  modeFromEntries,
  namesFromFiles,
  nextSeq,
  notesPath,
  parseArgs,
  parseInbox,
  parseRexEvent,
  parseSession,
  parseTabs,
  refusal,
  renderWorkers,
  replaceSection,
  reportText,
  sessionDirName,
  skeleton,
  trackerPath,
  undelivered,
  workerIdentity,
  workerRules,
  workerSessionId,
  workersFromEntries,
  worktreePath,
  worktreeRisk,
} from "./core.ts";

const SECTION = "orchestrator";
const STATUS = "orchestrate";
const NEW = "New orchestration...";
const TOOLS = ["dispatch", "message_worker", "close_worker"];
const COORDINATOR_POLL_MS = 3000; // without Rex events
const COORDINATOR_FALLBACK_MS = 30000; // with them, in case one is missed
const REX_RETRY_MS = 5000; // before restarting a `rex events` that exited
const READ_AFTER_MS = [0, 1000, 3000]; // a turn's last lines may land after its status
const TABLE_DEBOUNCE_MS = 1000;
const WORKER_FALLBACK_MS = 30000;
const WORKER_POLL_MS = 2000; // when the inbox can't be watched

/** A path with symlinks resolved (macOS /tmp is /private/tmp), as far as it exists. */
function realPath(path: string): string {
  try {
    return realpathSync(path);
  } catch {
    const parent = dirname(path);
    return parent === path ? path : join(realPath(parent), basename(path));
  }
}

const now = () => new Date().toISOString().slice(0, 16).replace("T", " ");
const expandHome = (path: string) => (path === "~" || path.startsWith("~/") ? join(homedir(), path.slice(1)) : path);
/** Where every orchestration's worktrees live: outside any repo. */
const worktreeRoot = () => realPath(expandHome(process.env.PI_ORCHESTRATE_ROOT || "~/.pi/orchestrations"));
const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

/** Runs fn one call at a time; calls during a run fold into one more run. */
function serial(fn: () => Promise<void>): () => Promise<void> {
  let running = false;
  let again = false;
  const trigger = async (): Promise<void> => {
    if (running) {
      again = true;
      return;
    }
    running = true;
    try {
      await fn();
    } catch {
      // Each caller's next trigger retries.
    } finally {
      running = false;
    }
    if (again) {
      again = false;
      return trigger();
    }
  };
  return trigger;
}

/** Writes a file atomically, so a reader never sees half of it. */
async function writeAtomic(path: string, text: string) {
  const temp = `${path}.${process.pid}.${randomUUID().slice(0, 8)}.tmp`;
  await writeFile(temp, text);
  await rename(temp, path);
}

export default function orchestrate(pi: ExtensionAPI) {
  let ctx: ExtensionContext | undefined;
  let mode: Mode = { kind: "off" };
  let workers = new Map<string, WorkerRecord>();
  let holdsLock = false;
  let coordinatorTimer: ReturnType<typeof setInterval> | undefined;
  let workerTimer: ReturnType<typeof setInterval> | undefined;
  const sessionFiles = new Map<string, { path: string; size: number }>();

  const run = async (cmd: string, args: string[], options: { cwd?: string; timeout?: number } = {}) => {
    try {
      return await pi.exec(cmd, args, { timeout: options.timeout ?? 20000, ...(options.cwd ? { cwd: options.cwd } : {}) });
    } catch (error) {
      return { code: 1, stdout: "", stderr: String(error) };
    }
  };
  const git = (args: string[], timeout?: number) => run("git", args, { timeout });
  const rexBlock = () => process.env.REX_BLOCK;
  const rex = (args: string[]) => run("rex", args, { timeout: 10000 });

  const text = (message: string, details: Record<string, unknown> = {}) => ({
    content: [{ type: "text" as const, text: message }],
    details,
  });

  // ------------------------------------------------------------ recorded state

  const recordWorker = (update: Partial<WorkerRecord> & { taskId: string }) => {
    const merged = { ...workers.get(update.taskId), ...update } as WorkerRecord;
    workers.set(update.taskId, merged);
    pi.appendEntry(WORKER_ENTRY, update);
    return merged;
  };

  // ------------------------------------------------------------ tracker

  const updateTracker = async (transform: (doc: string) => string) => {
    if (mode.kind !== "on") return;
    try {
      const doc = await readFile(mode.path, "utf8");
      const next = transform(doc);
      if (next !== doc) await writeAtomic(mode.path, next);
    } catch {
      // Tracker gone or unwritable: the session still holds the state.
    }
  };

  const livenessOf = async (worker: WorkerRecord, tabs: Set<string> | undefined): Promise<Liveness> => {
    if (worker.closed) return "closed";
    if (!worker.windowId || !tabs) return "unknown";
    if (!tabs.has(worker.windowId)) return "gone";
    const block = rexBlock();
    if (!worker.blockId || !block) return "unknown";
    const status = await rex([
      "api", "call", "-s", block, "block.method",
      JSON.stringify({ block_id: worker.blockId, method: "program_status" }),
    ]);
    return status.code === 0 ? livenessFromStatus(status.stdout) : "unknown";
  };

  const listTabs = async (): Promise<Set<string> | undefined> => {
    const block = rexBlock();
    if (!block) return undefined;
    const listed = await rex(["window", "ls", "-s", block, "--json"]);
    return listed.code === 0 ? new Set(parseTabs(listed.stdout).map((t) => t.window_id)) : undefined;
  };

  const refreshTable = async () => {
    const tabs = await listTabs();
    const rows = await Promise.all([...workers.values()].map(async (worker) => ({ worker, liveness: await livenessOf(worker, tabs) })));
    await updateTracker((doc) => replaceSection(doc, WORKERS_HEADING, renderWorkers(rows)));
  };

  // ------------------------------------------------------------ worker sessions → coordinator

  const sessionsRoot = () => (ctx ? dirname(ctx.sessionManager.getSessionDir()) : join(homedir(), ".pi/agent/sessions"));

  const findSessionFile = async (worker: WorkerRecord): Promise<string | undefined> => {
    const dir = join(sessionsRoot(), sessionDirName(worker.worktree));
    try {
      const file = (await readdir(dir)).find((f) => f.endsWith(`_${worker.sessionId}.jsonl`));
      return file ? join(dir, file) : undefined;
    } catch {
      return undefined;
    }
  };

  /** Passes a worker's new finished turns to the model, and moves its cursor. */
  const readWorker = async (worker: WorkerRecord) => {
    const known = sessionFiles.get(worker.taskId);
    const path = known?.path ?? (await findSessionFile(worker));
    if (!path) return;
    const size = (await stat(path).catch(() => undefined))?.size;
    if (size === undefined || size === known?.size) return;
    sessionFiles.set(worker.taskId, { path, size });
    const turns = finishedTurns(activeBranch(parseSession(await readFile(path, "utf8"))), worker.cursor);
    if (turns.length === 0) return;
    const wake = turns.some((t) => t.fromCoordinator);
    pi.sendMessage(
      { customType: "orchestrate-report", content: reportText(worker.taskId, worker.title, turns), display: true },
      wake ? { triggerTurn: true, deliverAs: "followUp" } : { deliverAs: "nextTurn" },
    );
    recordWorker({ taskId: worker.taskId, cursor: turns[turns.length - 1].endId });
  };

  const coordinating = () => mode.kind === "on" && holdsLock;

  // All reads go through one queue, so a worker's turns are never reported twice.
  const readAll = serial(async () => {
    if (!coordinating()) return;
    for (const worker of workers.values()) if (!worker.closed) await readWorker(worker);
  });
  const refreshTableNow = serial(async () => {
    if (coordinating()) await refreshTable();
  });
  let tableTimer: ReturnType<typeof setTimeout> | undefined;
  const scheduleTable = () => {
    if (tableTimer) clearTimeout(tableTimer);
    tableTimer = setTimeout(() => void refreshTableNow(), TABLE_DEBOUNCE_MS);
  };
  const readSoon = () => {
    for (const ms of READ_AFTER_MS) setTimeout(() => void readAll(), ms);
  };
  const pollCoordinator = async () => {
    await readAll();
    await refreshTableNow();
  };

  // ------------------------------------------------------------ Rex events → coordinator

  let events: ChildProcess | undefined;
  let eventsRetry: ReturnType<typeof setTimeout> | undefined;
  const lastState = new Map<string, Liveness>();

  const liveWorker = (match: (w: WorkerRecord) => boolean) => [...workers.values()].find((w) => !w.closed && match(w));

  const announceBlocked = (worker: WorkerRecord, msg: string | undefined) => {
    const message = blockedText(worker.taskId, worker.title, msg);
    ctx?.ui.notify(message, "warning");
    pi.sendMessage({ customType: "orchestrate-blocked", content: message, display: true }, { deliverAs: "nextTurn" });
  };

  const onRexEvent = (event: RexEvent) => {
    if (!coordinating()) return;
    if (event.kind === "closed") {
      const worker = liveWorker((w) => (!!event.blockId && w.blockId === event.blockId) || (!!event.windowId && w.windowId === event.windowId));
      if (worker) {
        lastState.delete(worker.taskId);
        scheduleTable();
      }
      return;
    }
    const worker = liveWorker((w) => w.blockId === event.blockId);
    if (!worker) return;
    const state: Liveness = event.kind === "status" ? event.state : "unknown";
    if (lastState.get(worker.taskId) === state) return;
    lastState.set(worker.taskId, state);
    scheduleTable();
    if (event.kind === "status" && event.state === "blocked") announceBlocked(worker, event.msg);
    if (state === "done" || state === "idle" || state === "error" || state === "unknown") readSoon();
  };

  /** Follows `rex events` for this session; false when not in Rex. */
  const startEvents = (): boolean => {
    const block = rexBlock();
    if (!block) return false;
    const child = spawn("rex", ["events", "-s", block, "--json"], { stdio: ["ignore", "pipe", "ignore"] });
    events = child;
    createInterface({ input: child.stdout }).on("line", (line) => {
      const event = parseRexEvent(line);
      if (event) onRexEvent(event);
    });
    let ended = false;
    const onEnd = () => {
      if (ended || events !== child) return;
      ended = true;
      events = undefined;
      // Restart, then catch up on whatever happened in between.
      eventsRetry = setTimeout(() => {
        if (!coordinating() || events) return;
        startEvents();
        void pollCoordinator();
      }, REX_RETRY_MS);
    };
    child.on("error", onEnd);
    child.on("exit", onEnd);
    return true;
  };

  const stopEvents = () => {
    if (eventsRetry) clearTimeout(eventsRetry);
    eventsRetry = undefined;
    const child = events;
    events = undefined;
    child?.kill();
  };

  const stopCoordinator = () => {
    if (coordinatorTimer) clearInterval(coordinatorTimer);
    coordinatorTimer = undefined;
    if (tableTimer) clearTimeout(tableTimer);
    tableTimer = undefined;
    stopEvents();
    lastState.clear();
  };
  const startCoordinator = () => {
    stopCoordinator();
    const live = startEvents();
    coordinatorTimer = setInterval(() => void pollCoordinator(), live ? COORDINATOR_FALLBACK_MS : COORDINATOR_POLL_MS);
    void pollCoordinator();
  };

  // ------------------------------------------------------------ lock: one live coordinator per orchestration

  const acquireLock = async (target: { home: string; name: string }, ask: boolean): Promise<boolean> => {
    const path = lockPath(target.home, target.name);
    const me = { pid: process.pid, session: ctx?.sessionManager.getSessionId() };
    try {
      const held = JSON.parse(await readFile(path, "utf8")) as { pid?: number; session?: string };
      if (held.pid && held.pid !== me.pid && alive(held.pid)) {
        const takeOver = ask && ctx?.hasUI
          ? await ctx.ui.confirm(`"${target.name}" is coordinated by another Pi`, `Process ${held.pid} holds it. Take over here?`)
          : false;
        if (!takeOver) return false;
      }
    } catch {
      // No lock, or unreadable: take it.
    }
    await mkdir(dirname(path), { recursive: true });
    await writeAtomic(path, JSON.stringify(me));
    return true;
  };

  const releaseLock = async () => {
    if (mode.kind !== "on" || !holdsLock) return;
    holdsLock = false;
    const path = lockPath(mode.home, mode.name);
    try {
      const held = JSON.parse(await readFile(path, "utf8")) as { pid?: number };
      if (held.pid === process.pid) await rm(path, { force: true });
    } catch {
      // Already gone.
    }
  };

  // ------------------------------------------------------------ mode

  const applyMode = () => {
    ctx?.ui.setStatus(STATUS, mode.kind === "on" ? `orchestrating: ${mode.name}${holdsLock ? "" : " (held elsewhere)"}` : undefined);
    const others = pi.getActiveTools().filter((name) => !TOOLS.includes(name));
    pi.setActiveTools(mode.kind === "on" ? [...others, ...TOOLS] : others);
    if (mode.kind === "on" && holdsLock) startCoordinator();
    else stopCoordinator();
  };

  /** The repository root (git, else jj) for a directory, or undefined. */
  const gitRoot = async (dir: string) => {
    const top = await git(["-C", dir, "rev-parse", "--show-toplevel"]);
    return top.code === 0 ? top.stdout.trim() : undefined;
  };
  const homeRoot = async (cwd: string) => {
    const root = await gitRoot(cwd);
    if (root) return root;
    const jj = await run("jj", ["root"], { cwd, timeout: 5000 });
    return jj.code === 0 && jj.stdout.trim() ? jj.stdout.trim() : cwd;
  };

  const existingNames = async (home: string) => {
    try {
      return namesFromFiles(await readdir(`${home}/${DIR}`));
    } catch {
      return [];
    }
  };

  const ensureTracker = async (home: string, name: string) => {
    const dir = `${home}/${DIR}`;
    await mkdir(dir, { recursive: true });
    await writeFile(`${dir}/.gitignore`, "*\n");
    const path = trackerPath(home, name);
    await writeFile(path, skeleton(name, home, now().slice(0, 10)), { flag: "wx" }).catch((error) => {
      if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
    });
    return path;
  };

  pi.registerCommand("orchestrate", {
    description: "Coordinate a named orchestration from this session (or: off)",
    getArgumentCompletions: async (prefix: string) => {
      const names = await existingNames(await homeRoot(process.cwd()));
      const items = ["off", ...names].filter((n) => n.startsWith(prefix) && n !== prefix).map((n) => ({ value: n, label: n }));
      return items.length > 0 ? items : null;
    },
    handler: async (args, commandCtx) => {
      ctx = commandCtx;
      const request = parseArgs(args);
      if (request.kind === "invalid") return commandCtx.ui.notify(`"${request.raw}" has no letters or digits to name it by`, "error");
      if (request.kind === "off") {
        if (mode.kind === "off") return commandCtx.ui.notify("Not orchestrating", "info");
        await releaseLock();
        pi.appendEntry(MODE_ENTRY, { off: true });
        mode = { kind: "off" };
        applyMode();
        return commandCtx.ui.notify("Orchestration mode off. Workers keep running in their tabs.", "info");
      }

      const home = await homeRoot(commandCtx.sessionManager.getCwd());
      let name: string | undefined;
      if (request.kind === "open") name = request.name;
      else {
        const names = await existingNames(home);
        const choice = names.length ? await commandCtx.ui.select("Orchestration:", [...names, NEW]) : NEW;
        if (choice === undefined) return;
        if (choice === NEW) {
          const typed = await commandCtx.ui.input("New orchestration name:", "e.g. checkout-rewrite");
          const parsed = parseArgs(typed ?? "");
          if (parsed.kind !== "open") return typed?.trim() ? commandCtx.ui.notify(`"${typed.trim()}" can't be used as a name`, "error") : undefined;
          name = parsed.name;
        } else name = choice;
      }
      if (!name) return;

      if (mode.kind === "on") await releaseLock();
      if (!(await acquireLock({ home, name }, true))) return commandCtx.ui.notify(`Left "${name}" with the other Pi.`, "info");
      holdsLock = true;
      const path = await ensureTracker(home, name);
      mode = { kind: "on", name, home, path };
      pi.appendEntry(MODE_ENTRY, { name, home, path });
      applyMode();
      if (!pi.getSessionName()) pi.setSessionName(`Orchestrate: ${name}`);
      commandCtx.ui.notify(`Orchestrating "${name}": ${path}`, "info");
    },
  });

  // ------------------------------------------------------------ workers: launching

  /** Opens the worker's Pi in a new background Rex tab; reopens its session if it exists. */
  const openTab = async (worker: WorkerRecord): Promise<{ windowId: string; blockId?: string } | { error: string }> => {
    const block = rexBlock();
    if (!block) return { error: "Workers run in Rex tabs, and this Pi isn't running in Rex." };
    const chosen = worker.model ?? (ctx?.model ? `${ctx.model.provider}/${ctx.model.id}` : undefined);
    const model = chosen ? ["--model", chosen] : [];
    const opened = await rex([
      "window", "new", "-s", block, `${worker.taskId} ${worker.title}`, "-c", worker.worktree, "--focus=false", "--json",
      "--", process.env.PI_ORCHESTRATE_PI || "pi", "--session-id", worker.sessionId, ...model,
    ]);
    if (opened.code !== 0) return { error: `rex window new failed: ${(opened.stderr || opened.stdout).trim()}` };
    try {
      const created = JSON.parse(opened.stdout) as { window_id?: string; block_ids?: string[] };
      if (!created.window_id) throw new Error("no window_id");
      return { windowId: created.window_id, blockId: created.block_ids?.[0] };
    } catch {
      return { error: `rex window new gave no window ID: ${opened.stdout.slice(0, 300)}` };
    }
  };

  /** Appends a message to the worker's inbox; its Pi delivers it. */
  const send = async (worker: WorkerRecord, kind: InboxMessage["kind"], message: string) => {
    const path = inboxPath(worker.worktree);
    const existing = parseInbox(await readFile(path, "utf8").catch(() => ""));
    const seq = nextSeq(existing);
    await appendFile(path, inboxLine({ seq, kind, text: message }));
    return seq;
  };

  /** The base for a new task branch: a dependency's branch, else the fetched origin default branch. */
  const baseFor = async (repo: string, after: WorkerRecord | undefined): Promise<string> => {
    if (after) return after.branch;
    const fetched = await git(["-C", repo, "fetch", "--quiet", "origin"], 120000);
    if (fetched.code === 0) {
      let head = await git(["-C", repo, "rev-parse", "--abbrev-ref", "origin/HEAD"]);
      if (head.code !== 0) {
        await git(["-C", repo, "remote", "set-head", "origin", "--auto"], 60000);
        head = await git(["-C", repo, "rev-parse", "--abbrev-ref", "origin/HEAD"]);
      }
      if (head.code === 0 && head.stdout.trim()) return head.stdout.trim();
    }
    return "HEAD";
  };

  /** Recreates a removed worktree from the task's branch (for reopening a closed task). */
  const ensureWorktree = async (worker: WorkerRecord): Promise<string | undefined> => {
    if (existsSync(worker.worktree)) return undefined;
    const added = await git(["-C", worker.repo, "worktree", "add", worker.worktree, worker.branch]);
    return added.code === 0 ? undefined : `git worktree add failed: ${(added.stderr || added.stdout).trim()}`;
  };

  pi.registerTool({
    name: "dispatch",
    label: "Dispatch",
    defaultActive: false,
    description:
      "Orchestrator mode: start the worker for one tracker task: a Pi in its own Rex tab, in a new git worktree and branch of the task's repo. It gets the brief as its first message and keeps its conversation until the task is closed.",
    promptSnippet: "Start the worker for one orchestration task",
    parameters: Type.Object({
      task_id: Type.String({ description: "Tracker task ID, e.g. T3" }),
      title: Type.String({ description: "Short task title, for the branch and tab" }),
      brief: Type.String({ description: "Self-contained instructions: goal, files, findings, constraints, done means" }),
      repo: Type.Optional(Type.String({ description: "Path of the task's repo; default the home repo" })),
      after: Type.Optional(Type.String({ description: "Task ID (same repo) whose branch this one starts from" })),
      model: Type.Optional(
        Type.String({
          description:
            "Worker model as provider/id, optionally :<thinking>. Omit unless the user or the Worker rules ask for one; default your model",
        }),
      ),
    }),
    async execute(_id, params, _signal, _onUpdate, toolCtx) {
      ctx = toolCtx;
      if (mode.kind !== "on") return text("Not in orchestrator mode: the user starts it with /orchestrate.");
      const doc = await readFile(mode.path, "utf8").catch(() => "");
      const gap = dispatchGap(doc, params.task_id);
      if (gap) return text(gap);
      const existing = workers.get(params.task_id);
      if (existing && !existing.closed) return text(`${params.task_id} already has a worker; send it more with message_worker.`);
      if (!rexBlock()) return text("Workers run in Rex tabs, and this Pi isn't running in Rex.");
      let model: string | undefined;
      if (params.model?.trim()) {
        const available = await toolCtx.modelRegistry.getAvailable();
        const scoped = (toolCtx.scopedModels ?? []).map((s) => s.model);
        const choice = resolveModel(params.model, available, scoped);
        if (!choice.ok) return text(choice.error);
        model = choice.spec;
      }

      const repoPath = params.repo ? resolve(mode.home, expandHome(params.repo)) : mode.home;
      const repo = await gitRoot(repoPath);
      if (!repo) return text(`${repoPath} isn't a git repository.`);
      const after = params.after ? workers.get(params.after) : undefined;
      if (params.after && !after) return text(`No worker recorded for ${params.after}, so there's no branch to start from.`);
      if (after && realPath(after.repo) !== realPath(repo)) return text(`${params.after} is in ${after.repo}; after only works within one repo. Name its PR in the brief instead.`);

      const worktree = worktreePath(worktreeRoot(), mode.home, mode.name, params.task_id);
      if (existsSync(worktree)) return text(`${worktree} already exists; close the old task first or pick another task ID.`);
      const branch = branchName(mode.name, params.task_id, params.title);
      const hasBranch = (await git(["-C", repo, "rev-parse", "--verify", "--quiet", `refs/heads/${branch}`])).code === 0;
      const base = hasBranch ? branch : await baseFor(repo, after);
      await mkdir(dirname(worktree), { recursive: true });
      // --no-track: a branch made from origin/main must not push to main.
      const added = await git(
        hasBranch
          ? ["-C", repo, "worktree", "add", worktree, branch]
          : ["-C", repo, "worktree", "add", "--no-track", "-b", branch, worktree, base],
      );
      if (added.code !== 0) return text(`git worktree add failed: ${(added.stderr || added.stdout).trim()}`);
      const notes = notesPath(mode.home, mode.name);
      await mkdir(notes, { recursive: true });

      const worker: WorkerRecord = {
        taskId: params.task_id,
        title: params.title,
        repo,
        worktree,
        branch,
        base,
        sessionId: workerSessionId(worktree),
        started: now(),
        ...(model ? { model } : {}),
      };
      const rules = workerRules(doc, repo);
      const sent = await send(
        worker,
        "brief",
        briefText({ name: mode.name, taskId: params.task_id, title: params.title, brief: params.brief, worktree, branch, base, notes, rules }),
      );
      const tab = await openTab(worker);
      if ("error" in tab) {
        recordWorker({ ...worker, sent });
        return text(`Worktree ${worktree} (branch ${branch}) is ready, but the tab didn't open: ${tab.error}. message_worker retries.`);
      }
      recordWorker({ ...worker, sent, windowId: tab.windowId, blockId: tab.blockId });
      sessionFiles.delete(params.task_id);
      await refreshTableNow();
      return text(`${params.task_id}'s worker started in a Rex tab, in ${worktree} on branch ${branch} (from ${base}). Its replies will come to you.`);
    },
  });

  pi.registerTool({
    name: "message_worker",
    label: "Message Worker",
    defaultActive: false,
    description:
      "Orchestrator mode: send a task's worker more instructions, review comments, or a correction. A busy worker gets it at its next safe point; an idle one starts on it. Reopens the worker (same conversation) if its tab or task was closed.",
    promptSnippet: "Send a message to a task's worker",
    parameters: Type.Object({
      task_id: Type.String({ description: "Tracker task ID" }),
      message: Type.String({ description: "What to tell the worker" }),
    }),
    async execute(_id, params, _signal, _onUpdate, toolCtx) {
      ctx = toolCtx;
      if (mode.kind !== "on") return text("Not in orchestrator mode: the user starts it with /orchestrate.");
      let worker = workers.get(params.task_id);
      if (!worker) return text(`${params.task_id} has no worker; start one with dispatch.`);
      const notes: string[] = [];
      if (worker.closed) {
        const problem = await ensureWorktree(worker);
        if (problem) return text(problem);
        worker = recordWorker({ taskId: worker.taskId, closed: "" }); // "" not undefined: JSON drops undefined
        notes.push("reopened the closed task");
      }
      const sent = await send(worker, "message", params.message);
      const tabs = await listTabs();
      if (!worker.windowId || !tabs?.has(worker.windowId)) {
        const tab = await openTab(worker);
        if ("error" in tab) return text(`Queued for ${params.task_id}, but its tab didn't open: ${tab.error}`);
        worker = recordWorker({ taskId: worker.taskId, windowId: tab.windowId, blockId: tab.blockId });
        notes.push("reopened its tab with the same conversation");
      }
      recordWorker({ taskId: worker.taskId, sent });
      return text(`Sent to ${params.task_id}'s worker${notes.length ? ` (${notes.join("; ")})` : ""}.`);
    },
  });

  pi.registerTool({
    name: "close_worker",
    label: "Close Worker",
    defaultActive: false,
    description:
      "Orchestrator mode: the user is done with a task. Closes its worker's tab and removes its worktree; the branch and the worker's session are kept. Refuses while the worker is working or the worktree has uncommitted changes, unless force is set.",
    promptSnippet: "Close a finished task's worker and worktree",
    parameters: Type.Object({
      task_id: Type.String({ description: "Tracker task ID" }),
      force: Type.Optional(Type.Boolean({ description: "Close anyway; only when the user said so" })),
    }),
    async execute(_id, params, _signal, _onUpdate, toolCtx) {
      ctx = toolCtx;
      if (mode.kind !== "on") return text("Not in orchestrator mode: the user starts it with /orchestrate.");
      const worker = workers.get(params.task_id);
      if (!worker) return text(`${params.task_id} has no worker.`);
      if (worker.closed) return text(`${params.task_id} is already closed.`);
      const tabs = await listTabs();
      const liveness = await livenessOf(worker, tabs);
      if (!params.force && (liveness === "working" || liveness === "blocked")) {
        return text(`${params.task_id}'s worker is ${liveness === "working" ? "still working" : "waiting for input"}. Ask the user before closing it with force.`);
      }
      if (!params.force && existsSync(worker.worktree)) {
        const risk = worktreeRisk((await git(["-C", worker.worktree, "status", "--porcelain"])).stdout);
        if (risk) return text(`${params.task_id}'s worktree ${worker.worktree} has ${risk}. Tell the user, and close with force only if they say so.`);
      }
      const notes: string[] = [];
      const block = rexBlock();
      if (block && worker.windowId && tabs?.has(worker.windowId)) {
        const closed = await rex(["api", "call", "-s", block, "session.close_window", JSON.stringify({ window_id: worker.windowId })]);
        if (closed.code !== 0) notes.push("its tab couldn't be closed");
      }
      if (existsSync(worker.worktree)) {
        const removed = await git(["-C", worker.repo, "worktree", "remove", ...(params.force ? ["--force"] : []), worker.worktree]);
        if (removed.code !== 0) notes.push(`worktree not removed: ${(removed.stderr || removed.stdout).trim()}`);
      }
      // Read anything it said last before it goes quiet.
      await readAll();
      recordWorker({ taskId: worker.taskId, closed: now() });
      await refreshTableNow();
      return text(`${params.task_id} closed; branch ${worker.branch} and the worker's session are kept (message_worker reopens it).${notes.length ? ` Notes: ${notes.join("; ")}.` : ""}`);
    },
  });

  // ------------------------------------------------------------ worker side: inbox → this Pi

  let delivered = new Set<number>();
  let inboxWatcher: FSWatcher | undefined;
  const deliverInbox = async (worktree: string) => {
    if (!ctx) return;
    const pending = undelivered(parseInbox(await readFile(inboxPath(worktree), "utf8").catch(() => "")), delivered);
    for (const message of pending) {
      delivered.add(message.seq);
      pi.appendEntry(DELIVERED_ENTRY, { seq: message.seq });
      if (ctx.isIdle()) pi.sendUserMessage(inboundText(message));
      else pi.sendUserMessage(inboundText(message), { deliverAs: message.kind === "brief" ? "followUp" : "steer" });
    }
  };

  /**
   * Delivers the inbox whenever the coordinator writes it. The inbox may not
   * exist yet, so this watches its folder. Falls back to polling.
   */
  const startWorker = (worktree: string) => {
    const deliver = serial(() => deliverInbox(worktree));
    const inbox = inboxPath(worktree);
    try {
      inboxWatcher = watch(dirname(inbox), (_type, file) => {
        if (file === null || file === basename(inbox)) void deliver();
      });
      inboxWatcher.on("error", () => {
        stopWorker();
        workerTimer = setInterval(() => void deliver(), WORKER_POLL_MS);
      });
      workerTimer = setInterval(() => void deliver(), WORKER_FALLBACK_MS);
    } catch {
      workerTimer = setInterval(() => void deliver(), WORKER_POLL_MS);
    }
    setTimeout(() => void deliver(), 500);
  };

  const stopWorker = () => {
    if (workerTimer) clearInterval(workerTimer);
    workerTimer = undefined;
    inboxWatcher?.close();
    inboxWatcher = undefined;
  };

  // ------------------------------------------------------------ lifecycle

  pi.on("session_start", async (_event, startCtx) => {
    ctx = startCtx;
    stopCoordinator();
    stopWorker();
    sessionFiles.clear();
    const branch = startCtx.sessionManager.getBranch();

    const identity = workerIdentity(worktreeRoot(), realPath(startCtx.sessionManager.getCwd()), startCtx.sessionManager.getSessionId());
    if (identity) {
      delivered = deliveredFromEntries(branch);
      startWorker(identity.worktree);
    }

    mode = modeFromEntries(branch);
    workers = workersFromEntries(branch);
    holdsLock = mode.kind === "on" ? await acquireLock(mode, false) : false;
    if (mode.kind === "on" && !holdsLock) {
      startCtx.ui.notify(`"${mode.name}" is coordinated by another Pi; run /orchestrate ${mode.name} to take over.`, "warning");
    }
    applyMode();
  });

  pi.on("session_shutdown", async () => {
    stopCoordinator();
    stopWorker();
    await releaseLock();
  });

  pi.on("tool_call", (event, callCtx) => {
    if (mode.kind !== "on") return;
    const raw = (event.input as { path?: unknown }).path;
    const target = typeof raw === "string" ? realPath(isAbsolute(raw) ? raw : resolve(callCtx.sessionManager.getCwd(), raw)) : undefined;
    const reason = refusal(event.toolName, target, realPath(mode.path));
    if (reason) return { block: true, reason };
  });

  pi.on("before_agent_start", (event) => {
    const sections = event.systemPromptOptions.sections;
    if (mode.kind === "on") sections[SECTION] = instructions({ ...mode, notes: notesPath(mode.home, mode.name) });
    else delete sections[SECTION];
  });
}
