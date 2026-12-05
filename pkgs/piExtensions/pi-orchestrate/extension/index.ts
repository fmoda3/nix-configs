/**
 * Orchestrator mode for pi.
 *
 * `/orchestrate [name]` makes this session the coordinator of a named
 * orchestration, tracked at <repo>/.pi/orchestrations/<name>.md. The model
 * starts workers with `dispatch` and continues them with `follow_up`; both go
 * through pi-subagents' RPC, in Rex tabs when Pi runs in Rex. pi-orchestrate
 * itself records every run and completion in the tracker's Runs table, so the
 * bookkeeping doesn't depend on the model.
 *
 * The instructions go into the system prompt, never into a user message, so
 * routers that classify the first prompt (pi-auto-router) still see the
 * user's own words. Workers inherit the session's model, so from a router
 * session (pi-auto-router) each worker's own task is routed. dispatch passes
 * no model on purpose: pi-subagents checks an explicit model against the one
 * that answers, which a router never matches in a Rex tab. `/orchestrate off` ends the mode; the
 * mode and runs are saved in the session.
 */
import { randomUUID } from "node:crypto";
import { realpathSync } from "node:fs";
import { mkdir, readFile, readdir, writeFile } from "node:fs/promises";
import { basename, dirname, isAbsolute, join, resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import {
  DIR,
  ENTRY_TYPE,
  RUN_ENTRY_TYPE,
  RUNS_HEADING,
  type Mode,
  type RunRecord,
  type Tab,
  artifactPaths,
  completionStatus,
  followUpBrief,
  dispatchGap,
  instructions,
  latestRunOf,
  modeFromEntries,
  newWorkerTab,
  parseTabs,
  namesFromFiles,
  parseArgs,
  refusal,
  renderRuns,
  replaceSection,
  runsFromEntries,
  skeleton,
  spawnParams,
  trackerPath,
} from "./core.ts";

const SECTION = "orchestrator";
const STATUS = "orchestrate";
const NEW = "New orchestration...";
const RPC_TIMEOUT_MS = 60_000;
const TOOLS = ["dispatch", "follow_up"];
const TAB_POLLS = 30;
const TAB_POLL_MS = 500;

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

type RpcReply = { success: boolean; data?: unknown; error?: { code?: string; message?: string } };

export default function orchestrate(pi: ExtensionAPI) {
  let mode: Mode = { kind: "off" };
  let runs = new Map<string, RunRecord>();
  const inRex = () => Boolean(process.env.REX_BLOCK);

  /** Shows the mode in the footer, and offers dispatch and follow_up only while it's on. */
  const applyMode = (ctx: ExtensionContext) => {
    ctx.ui.setStatus(STATUS, mode.kind === "on" ? `orchestrating: ${mode.name}` : undefined);
    const others = pi.getActiveTools().filter((name) => !TOOLS.includes(name));
    pi.setActiveTools(mode.kind === "on" ? [...others, ...TOOLS] : others);
  };

  /** One pi-subagents RPC call; rejects with its error message. */
  const rpc = (method: string, params: Record<string, unknown>): Promise<unknown> =>
    new Promise((resolvePromise, reject) => {
      const requestId = randomUUID();
      const timer = setTimeout(() => {
        unsubscribe();
        reject(new Error(`pi-subagents didn't answer ${method} (is pi-subagents installed?)`));
      }, RPC_TIMEOUT_MS);
      const unsubscribe = pi.events.on(`subagents:rpc:v1:reply:${requestId}`, (raw: unknown) => {
        clearTimeout(timer);
        unsubscribe();
        const reply = raw as RpcReply;
        if (reply.success) resolvePromise(reply.data);
        else reject(new Error(reply.error?.message ?? `${method} failed`));
      });
      pi.events.emit("subagents:rpc:v1:request", { version: 1, requestId, method, params });
    });

  /** Rewrites the tracker's Runs table from the recorded runs. */
  const writeRuns = async () => {
    if (mode.kind !== "on") return;
    try {
      const doc = await readFile(mode.path, "utf8");
      await writeFile(mode.path, replaceSection(doc, RUNS_HEADING, renderRuns(runs.values())));
    } catch {
      // Tracker gone or unwritable: the session entries still hold the runs.
    }
  };

  const record = async (run: RunRecord) => {
    runs.set(run.runId, run);
    pi.appendEntry(RUN_ENTRY_TYPE, run);
    await writeRuns();
  };

  /** The run ID in a spawn or resume reply. */
  const runIdOf = (data: unknown): string | undefined => {
    const d = data as { runId?: unknown; id?: unknown; details?: { runId?: unknown; asyncId?: unknown } } | undefined;
    for (const value of [d?.runId, d?.details?.runId, d?.details?.asyncId, d?.id]) {
      if (typeof value === "string" && value) return value;
    }
    return undefined;
  };

  const listTabs = async (): Promise<Tab[]> => {
    const block = process.env.REX_BLOCK;
    if (!block) return [];
    try {
      const listed = await pi.exec("rex", ["window", "ls", "-s", block, "--json"], { timeout: 5000 });
      return listed.code === 0 ? parseTabs(listed.stdout) : [];
    } catch {
      return [];
    }
  };

  /** Waits for the worker tab opened since `before` and names it (best effort). */
  const labelNewTab = async (before: Tab[], label: string) => {
    const block = process.env.REX_BLOCK;
    if (!block) return;
    for (let attempt = 0; attempt < TAB_POLLS; attempt++) {
      await new Promise((r) => setTimeout(r, TAB_POLL_MS));
      const tab = newWorkerTab(before, await listTabs());
      if (!tab) continue;
      await pi
        .exec("rex", ["api", "call", "-s", block, "session.set_window_label", JSON.stringify({ window_id: tab.window_id, label })], { timeout: 5000 })
        .catch(() => undefined);
      return;
    }
  };

  /**
   * Runs one launch at a time, so each can tell its tab from the others':
   * note the tabs, launch, then wait for the new tab and name it.
   */
  let launches: Promise<unknown> = Promise.resolve();
  const launch = <T>(label: string, start: () => Promise<T>): Promise<T> => {
    const run = launches.then(async () => {
      const before = inRex() ? await listTabs() : [];
      const result = await start();
      if (inRex()) await labelNewTab(before, label);
      return result;
    });
    launches = run.catch(() => undefined);
    return run;
  };

  /** The repository root (jj or git), or the session's directory. */
  const repoRoot = async (cwd: string): Promise<string> => {
    for (const [cmd, args] of [
      ["jj", ["root"]],
      ["git", ["rev-parse", "--show-toplevel"]],
    ] as const) {
      try {
        const result = await pi.exec(cmd, [...args], { cwd, timeout: 5000 });
        const root = result.stdout.trim();
        if (result.code === 0 && root) return root;
      } catch {
        // Not installed: try the next one.
      }
    }
    return cwd;
  };

  const existingNames = async (root: string): Promise<string[]> => {
    try {
      return namesFromFiles(await readdir(`${root}/${DIR}`));
    } catch {
      return [];
    }
  };

  /** Creates the tracker if missing; the directory ignores itself in git. */
  const ensureTracker = async (root: string, name: string): Promise<string> => {
    const dir = `${root}/${DIR}`;
    await mkdir(dir, { recursive: true });
    await writeFile(`${dir}/.gitignore`, "*\n");
    const path = trackerPath(root, name);
    await writeFile(path, skeleton(name, now().slice(0, 10)), { flag: "wx" }).catch((error) => {
      if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
    });
    return path;
  };

  const askNewName = async (ctx: ExtensionContext): Promise<string | undefined> => {
    const typed = await ctx.ui.input("New orchestration name:", "e.g. checkout-rewrite");
    const request = parseArgs(typed ?? "");
    if (request.kind === "open") return request.name;
    if (typed?.trim()) ctx.ui.notify(`"${typed.trim()}" can't be used as a name`, "error");
    return undefined;
  };

  const text = (message: string, details: Record<string, unknown> = {}) => ({
    content: [{ type: "text" as const, text: message }],
    details,
  });

  pi.registerTool({
    name: "dispatch",
    label: "Dispatch",
    defaultActive: false,
    description:
      "Orchestrator mode: start a worker (a separate Pi, in its own Rex tab when in Rex) on one tracker task. Its run is recorded in the tracker; you are woken when it finishes.",
    promptSnippet: "Start a worker on one orchestration task",
    parameters: Type.Object({
      task_id: Type.String({ description: "Tracker task ID, e.g. T3" }),
      title: Type.String({ description: "Short task title, used for the run and the tab" }),
      brief: Type.String({ description: "Self-contained instructions: goal, files, findings, constraints, done means" }),
      agent: Type.Optional(Type.String({ description: "pi-subagents agent; default worker" })),
      worktree: Type.Optional(Type.Boolean({ description: "Run in its own git worktree" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      if (mode.kind !== "on") return text("Not in orchestrator mode: the user starts it with /orchestrate.");
      const gap = dispatchGap(await readFile(mode.path, "utf8").catch(() => ""), params.task_id);
      if (gap) return text(gap);
      const agent = params.agent?.trim() || "worker";
      const data = await launch(`${params.task_id} ${params.title}`, () => rpc(
        "spawn",
        spawnParams({
          agent,
          brief: params.brief,
          cwd: ctx.sessionManager.getCwd(),
          inRex: inRex(),
          worktree: params.worktree,
        }),
      ));
      const runId = runIdOf(data);
      if (!runId) return text(`Started, but pi-subagents returned no run ID: ${JSON.stringify(data).slice(0, 500)}`);
      await record({ runId, taskId: params.task_id, title: params.title, agent, status: "running", started: now() });
      return text(`${params.task_id} dispatched to ${agent} as run ${runId}${inRex() ? " in a Rex tab" : ""}.`, { runId });
    },
  });

  pi.registerTool({
    name: "follow_up",
    label: "Follow Up",
    defaultActive: false,
    description:
      "Orchestrator mode: continue a task after its worker finished (e.g. review comments on its PR). Starts a new worker, in a new Rex tab when in Rex, that gets the earlier worker's brief, report and transcript. The new run is recorded.",
    promptSnippet: "Continue a task after its worker finished",
    parameters: Type.Object({
      task_id: Type.String({ description: "Tracker task ID to continue" }),
      message: Type.String({ description: "What the worker should do next" }),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      if (mode.kind !== "on") return text("Not in orchestrator mode: the user starts it with /orchestrate.");
      const last = latestRunOf(runs, params.task_id);
      if (!last) return text(`No run recorded for ${params.task_id}; start one with dispatch.`);
      if (last.status === "running") {
        return text(`${params.task_id}'s worker (run ${last.runId}) is still running; steer it with subagent({ action: "steer" }).`);
      }
      const paths = artifactPaths(ctx.sessionManager.getSessionDir(), last.runId, last.agent);
      const [earlierBrief, earlierReport] = await Promise.all(
        [paths.input, paths.output].map((p) => readFile(p, "utf8").catch(() => undefined)),
      );
      const brief = followUpBrief({
        taskId: last.taskId,
        title: last.title,
        message: params.message,
        earlierBrief,
        earlierReport,
        transcriptPath: paths.transcript,
      });
      const data = await launch(`${last.taskId} ${last.title}`, () =>
        rpc(
          "spawn",
          spawnParams({
            agent: last.agent,
            brief,
            cwd: ctx.sessionManager.getCwd(),
            inRex: inRex(),
            }),
        ),
      );
      const runId = runIdOf(data);
      if (!runId) return text(`Started, but pi-subagents returned no run ID: ${JSON.stringify(data).slice(0, 500)}`);
      await record({ ...last, runId, status: "running", started: now(), finished: undefined, continues: last.runId });
      return text(`${params.task_id} continues as run ${runId}${inRex() ? " in a new Rex tab" : ""}.`, { runId });
    },
  });

  pi.events.on("subagent:async-complete", (raw: unknown) => {
    const payload = raw as { runId?: unknown; status?: unknown; success?: unknown };
    const run = typeof payload.runId === "string" ? runs.get(payload.runId) : undefined;
    if (!run) return;
    void record({ ...run, status: completionStatus(payload), finished: now() });
  });

  pi.registerCommand("orchestrate", {
    description: "Coordinate a named orchestration from this session (or: off)",
    getArgumentCompletions: async (prefix: string) => {
      const names = await existingNames(await repoRoot(process.cwd()));
      const items = ["off", ...names]
        .filter((n) => n.startsWith(prefix) && n !== prefix)
        .map((n) => ({ value: n, label: n }));
      return items.length > 0 ? items : null;
    },
    handler: async (args, ctx) => {
      const request = parseArgs(args);
      if (request.kind === "invalid") {
        return ctx.ui.notify(`"${request.raw}" has no letters or digits to name it by`, "error");
      }
      if (request.kind === "off") {
        if (mode.kind === "off") return ctx.ui.notify("Not orchestrating", "info");
        pi.appendEntry(ENTRY_TYPE, { off: true });
        mode = { kind: "off" };
        applyMode(ctx);
        return ctx.ui.notify("Orchestration mode off", "info");
      }

      const root = await repoRoot(ctx.sessionManager.getCwd());
      let name: string | undefined;
      if (request.kind === "open") {
        name = request.name;
      } else {
        const names = await existingNames(root);
        const choice = names.length ? await ctx.ui.select("Orchestration:", [...names, NEW]) : NEW;
        if (choice === undefined) return;
        name = choice === NEW ? await askNewName(ctx) : choice;
      }
      if (!name) return;

      const path = await ensureTracker(root, name);
      mode = { kind: "on", name, path };
      pi.appendEntry(ENTRY_TYPE, { name, path });
      await writeRuns();
      applyMode(ctx);
      if (!pi.getSessionName()) pi.setSessionName(`Orchestrate: ${name}`);
      ctx.ui.notify(`Orchestrating "${name}": ${path}`, "info");
    },
  });

  pi.on("session_start", async (_event, ctx) => {
    const branch = ctx.sessionManager.getBranch();
    mode = modeFromEntries(branch);
    runs = runsFromEntries(branch);
    applyMode(ctx);
  });

  pi.on("tool_call", (event, ctx) => {
    if (mode.kind !== "on") return;
    const raw = (event.input as { path?: unknown }).path;
    const target =
      typeof raw === "string"
        ? realPath(isAbsolute(raw) ? raw : resolve(ctx.sessionManager.getCwd(), raw))
        : undefined;
    const reason = refusal(event.toolName, target, realPath(mode.path), event.input);
    if (reason) return { block: true, reason };
  });

  pi.on("before_agent_start", (event) => {
    const sections = event.systemPromptOptions.sections;
    if (mode.kind === "on") sections[SECTION] = instructions(mode, inRex());
    else delete sections[SECTION];
  });
}
