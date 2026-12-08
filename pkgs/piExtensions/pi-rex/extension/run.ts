/**
 * Commands the user can watch: run_in_pane runs a command in a Rex pane beside
 * Pi's, without taking focus, and returns its exit status and output.
 * check_pane reads, waits on, or stops one that is still going (a dev server,
 * a watcher, or a run that outlived its timeout). Stopping a run closes its
 * pane once it exits.
 *
 * It's meant for long-lived things the user wants beside them (dev servers,
 * watchers) or commands they ask to watch; builds and tests stay with bash or
 * pi-processes, so the user isn't left closing panes they never needed.
 *
 * There is at most one finished runner pane: a new run closes finished ones
 * and takes their place. A run still going keeps its pane.
 *
 * The pane reports working, done, or error (OSC 7501) and stays open after
 * the command exits, so the user can scroll back through it.
 *
 * A run started without waiting is watched until it exits. A crash (any
 * status but 0 or 130) is put before Pi's next step when Pi is busy, and
 * shown as a notice when it's idle; a clean exit is passed along quietly.
 * Either way the model sees it by its next turn. A run stopped with ctrl+c
 * or check_pane, or whose pane was closed, is not reported.
 */
import { type ChildProcess, spawn } from "node:child_process";
import { mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { type ExtensionAPI, type ExtensionContext, DEFAULT_MAX_BYTES, DEFAULT_MAX_LINES, formatSize, truncateTail } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

const DEFAULT_TIMEOUT_S = 600;
const OUTPUT_LINES = Math.min(DEFAULT_MAX_LINES, 400);
const OUTPUT_BYTES = Math.min(DEFAULT_MAX_BYTES, 30 * 1024);
const EXIT_NOTE_LINES = 30; // output lines in an exit report

/** A command started in a pane, by its run ID (run-1, run-2, ...). */
interface Run {
  readonly id: string;
  readonly blockId: string;
  readonly command: string;
}

type RunState = "running" | "finished" | "gone";

// ------------------------------------------------------------------ pure

/**
 * Runs the command with bash in the pane: shows it, reports status, and
 * leaves its exit status on screen.
 */
const WRAPPER = String.raw`
cmd=$1
# Outlive ctrl+c, so an interrupted run still reports and shows its status.
# (A handler, not '': an ignored signal would stay ignored in the command.)
trap : INT
status() {
  msg=$(printf %s "$2" | tr '\n\t' '  ' | cut -c1-200 | base64 | tr -d '\n')
  printf '\033]7501;state=%s:app=pi-run:msg=%s\033\\' "$1" "$msg"
}
printf '\033[2m$ %s\033[0m\n' "$cmd"
status working "$cmd"
bash -c "$cmd"
rc=$?
if [ "$rc" -eq 0 ]; then status done "$cmd"; else status error "exit $rc: $cmd"; fi
printf '\n\033[2m[exit %s]\033[0m\n' "$rc"
exit "$rc"
`;

/** Beside Pi's pane: to the right when there's room for two 80-column panes. */
export function splitDirection(columns: number | undefined): "right" | "below" {
  return (columns ?? 0) >= 160 ? "right" : "below";
}

/** `rex split` argv for a run. */
export function splitArgv(piBlock: string, direction: string, cwd: string, label: string, command: string): string[] {
  return [
    "split", "-s", piBlock, "-b", piBlock, `--split=${direction}`, "--ratio", "40",
    "-c", cwd, "--label", label, "--focus=false", "--keep-open", "--json",
    "--", "sh", "-c", WRAPPER, "sh", command,
  ];
}

/**
 * The state of a run, from its pane's program status (the wrapper reports
 * it) and, should the wrapper have died, whether the pane's program exited.
 */
export function runState(statusJson: string | undefined, processJson: string | undefined): RunState {
  if (statusJson === undefined) return "gone";
  try {
    const records = (JSON.parse(statusJson) as { records?: { state?: string; app?: string }[] }).records ?? [];
    const state = records.find((r) => r.app === "pi-run")?.state;
    if (state === "done" || state === "error") return "finished";
    if (state === "working") return "running";
    const exited = processJson && (JSON.parse(processJson) as { last_exit?: unknown }).last_exit;
    return exited ? "finished" : "running";
  } catch {
    return "running";
  }
}

/** How to pass on a background run's exit. */
export type ExitReport = "silent" | "crash" | "clean";

/**
 * Pure: exits on purpose (ctrl+c, check_pane stop, closed pane) and exits
 * Pi already heard about (check_pane wait) aren't news.
 */
export function exitReport(code: number | undefined, known: boolean): ExitReport {
  if (code === undefined || known || code === 130) return "silent";
  return code === 0 ? "clean" : "crash";
}

/** The exit status `rex wait --json` printed, if the command exited. */
export function exitCode(waitJson: string): number | undefined {
  try {
    const parsed = JSON.parse(waitJson) as { exit_code?: unknown; payload?: { exit_code?: unknown } };
    const code = parsed.exit_code ?? parsed.payload?.exit_code;
    return typeof code === "number" ? code : undefined;
  } catch {
    return undefined;
  }
}

// ------------------------------------------------------------------ shell

export function registerRunTools(pi: ExtensionAPI, piBlock: string) {
  const runs = new Map<string, Run>();
  let next = 1;
  let ctx: ExtensionContext | undefined;
  const watchers = new Map<string, ChildProcess>();
  const silenced = new Set<string>();

  const rex = (args: string[], options: { timeout?: number; signal?: AbortSignal } = {}) =>
    pi.exec("rex", args, { timeout: options.timeout ?? 10000, ...(options.signal ? { signal: options.signal } : {}) });

  const blockMethod = async (blockId: string, method: string): Promise<string | undefined> => {
    const result = await rex(["api", "call", "-s", piBlock, "block.method", JSON.stringify({ block_id: blockId, method })]);
    return result.code === 0 ? result.stdout : undefined;
  };

  const stateOf = async (run: Run) =>
    runState(await blockMethod(run.blockId, "program_status"), await blockMethod(run.blockId, "process"));

  /** Closes the panes of finished runs, and forgets runs whose pane is gone. */
  const close = (run: Run) =>
    rex(["api", "call", "-s", piBlock, "block.close", JSON.stringify({ block_id: run.blockId })]);

  const sweep = async () => {
    for (const run of [...runs.values()]) {
      const state = await stateOf(run);
      if (state === "running") continue;
      if (state === "finished") await close(run);
      runs.delete(run.id);
    }
  };

  /** The pane's text, newest last, cut to fit; the full text goes to a file when cut. */
  const output = async (run: Run): Promise<string> => {
    const captured = await rex(["capture", "-s", piBlock, "-b", run.blockId, "--trim", "--unwrap"], { timeout: 20000 });
    const full = captured.code === 0 ? captured.stdout : `(couldn't read the pane: ${captured.stderr.trim()})`;
    const cut = truncateTail(full, { maxLines: OUTPUT_LINES, maxBytes: OUTPUT_BYTES });
    if (!cut.truncated) return cut.content;
    const dir = await mkdtemp(join(tmpdir(), "pi-run-"));
    const file = join(dir, `${run.id}.log`);
    await writeFile(file, full);
    return `[Showing the last ${cut.outputLines} of ${cut.totalLines} lines (${formatSize(cut.outputBytes)} of ${formatSize(cut.totalBytes)}). Full output: ${file}]\n${cut.content}`;
  };

  /** Waits for the run to exit; undefined if it is still going after timeoutS. */
  const waitFor = async (run: Run, timeoutS: number, signal: AbortSignal | undefined) => {
    const waited = await rex(["wait", "-s", piBlock, run.blockId, "--for", `${timeoutS}s`, "--json"], {
      timeout: (timeoutS + 15) * 1000,
      signal,
    });
    if (signal?.aborted) return undefined;
    const code = exitCode(waited.stdout);
    if (code !== undefined) return code;
    // `rex wait` exits 1 on its timeout; tell that from a command that exited 1.
    return (await stateOf(run)) === "running" ? undefined : waited.code;
  };

  const stop = async (run: Run) => {
    silenced.add(run.id);
    await rex(["send-key", "-s", piBlock, "-b", run.blockId, "ctrl+c"]);
  };

  /** Passes on how a background run ended, per exitReport. */
  const onBackgroundExit = async (run: Run, code: number | undefined) => {
    const kind = exitReport(code, silenced.has(run.id) || (await stateOf(run)) === "gone");
    if (kind === "silent" || !ctx) return;
    const tail = truncateTail(await output(run), { maxLines: EXIT_NOTE_LINES, maxBytes: OUTPUT_BYTES }).content;
    const head = kind === "crash"
      ? `${run.id} (\`${run.command}\`), started without waiting, exited with status ${code}.`
      : `${run.id} (\`${run.command}\`) finished with status 0.`;
    const message = { customType: "pi-rex-run", content: `${head}\n\n${tail}`, display: true };
    const busy = !ctx.isIdle();
    if (kind === "crash" && !busy) ctx.ui.notify(head, "warning");
    pi.sendMessage(message, { deliverAs: busy ? "steer" : "nextTurn" });
  };

  /** Watches a background run until it exits. */
  const watch = (run: Run) => {
    const child = spawn("rex", ["wait", "-s", piBlock, run.blockId, "--json"], { stdio: ["ignore", "pipe", "ignore"] });
    watchers.set(run.id, child);
    let out = "";
    child.stdout.on("data", (chunk) => (out += chunk));
    child.on("error", () => watchers.delete(run.id));
    child.on("exit", (status) => {
      if (watchers.get(run.id) !== child) return; // stopped with the session
      watchers.delete(run.id);
      void onBackgroundExit(run, exitCode(out) ?? (status ?? undefined)).catch(() => undefined);
    });
  };

  pi.on("session_start", (_event, startCtx) => {
    ctx = startCtx;
  });
  pi.on("session_shutdown", () => {
    const children = [...watchers.values()];
    watchers.clear();
    for (const child of children) child.kill();
  });

  const text = (message: string, details: Record<string, unknown> = {}) => ({
    content: [{ type: "text" as const, text: message }],
    details,
  });

  /** The tool result for a run that exited, or is still going. */
  const report = async (run: Run, code: number | undefined, note = "") => {
    // Pi has the exit status now; its watcher needn't report it again.
    if (code !== undefined) silenced.add(run.id);
    const out = await output(run);
    const head = code === undefined
      ? `${run.id} is still running in its pane${note}. Use check_pane to read it again, wait for it, or stop it.`
      : `${run.id} exited with status ${code}${note}.`;
    return text(`${head}\n\n${out}`, { run: run.id, blockId: run.blockId, exitCode: code });
  };

  pi.registerTool({
    name: "run_in_pane",
    label: "Run in Pane",
    description:
      "Run a shell command (bash) in a visible Rex pane beside this Pi, for long-lived dev servers and watchers the user wants to see, or a command the user asked to watch. Returns its exit status and output. With wait false it returns at once; read, wait on, or stop it with check_pane (stopping closes the pane).",
    promptSnippet: "Run a dev server or watcher in a pane beside Pi the user can see",
    promptGuidelines: [
      "Use run_in_pane only for long-lived dev servers and watchers the user would want beside them, or when the user explicitly asks to watch a command. Start these with wait false.",
      "Don't use run_in_pane for builds, test runs, nix builds, installs, or other commands that finish on their own: use bash for short ones and the process tool for long or background ones, so the user isn't left closing panes.",
      "When you're done with a run_in_pane server or watcher, stop it with check_pane stop, which also closes its pane.",
    ],
    parameters: Type.Object({
      command: Type.String({ description: "Command to run with bash" }),
      cwd: Type.Optional(Type.String({ description: "Working directory; default the session's" })),
      wait: Type.Optional(Type.Boolean({ description: "Wait for it to exit (default true); false returns at once" })),
      timeout_seconds: Type.Optional(Type.Number({ description: `How long to wait (default ${DEFAULT_TIMEOUT_S}); it keeps running after` })),
    }),
    async execute(_id, params, signal, _onUpdate, toolCtx) {
      ctx = toolCtx;
      await sweep();
      const id = `run-${next++}`;
      const size = await blockMethod(piBlock, "size");
      const columns = size ? (JSON.parse(size) as { columns?: number }).columns : undefined;
      const cwd = params.cwd ?? toolCtx.sessionManager.getCwd();
      const split = await rex(splitArgv(piBlock, splitDirection(columns), cwd, `pi ${id}`, params.command));
      if (split.code !== 0) return text(`Couldn't open a pane: ${(split.stderr || split.stdout).trim()}`);
      const blockId = (JSON.parse(split.stdout) as { block_ids?: string[] }).block_ids?.[0];
      if (!blockId) return text(`Couldn't open a pane: no block ID in ${split.stdout.slice(0, 200)}`);
      const run: Run = { id, blockId, command: params.command };
      runs.set(id, run);

      if (params.wait === false) {
        // Give it a moment, so the first lines (or an early failure) come back.
        await new Promise((r) => setTimeout(r, 2000));
        const code = (await stateOf(run)) === "running" ? undefined : await waitFor(run, 1, signal);
        if (code === undefined) watch(run);
        return report(run, code, code === undefined ? " (started without waiting; you'll hear if it exits)" : " (started without waiting)");
      }

      const code = await waitFor(run, params.timeout_seconds ?? DEFAULT_TIMEOUT_S, signal);
      if (signal?.aborted) {
        await stop(run);
        const stopped = await waitFor(run, 5, undefined);
        return report(run, stopped, stopped === undefined ? " (interrupted: sent ctrl+c, but it hasn't exited)" : " (interrupted with ctrl+c)");
      }
      if (code === undefined) watch(run);
      return report(run, code, code === undefined ? ` after ${params.timeout_seconds ?? DEFAULT_TIMEOUT_S}s` : "");
    },
  });

  pi.registerTool({
    name: "check_pane",
    label: "Check Pane",
    description:
      "Read the output of a run_in_pane run, wait for it to exit, or stop it (ctrl+c, then close its pane). Use for servers, watchers, and runs still going after their timeout.",
    promptSnippet: "Read, wait on, or stop a run_in_pane run",
    parameters: Type.Object({
      run: Type.String({ description: "Run ID from run_in_pane, e.g. run-2" }),
      action: Type.Optional(Type.Union([Type.Literal("read"), Type.Literal("wait"), Type.Literal("stop")], { description: "read (default), wait, or stop" })),
      timeout_seconds: Type.Optional(Type.Number({ description: `For wait: how long (default ${DEFAULT_TIMEOUT_S})` })),
    }),
    async execute(_id, params, signal) {
      const run = runs.get(params.run);
      if (!run) return text(`No run ${params.run}; its pane was closed or replaced. Runs: ${[...runs.keys()].join(", ") || "none"}.`);
      if ((await stateOf(run)) === "gone") {
        runs.delete(run.id);
        return text(`${run.id}'s pane was closed.`);
      }
      const action = params.action ?? "read";
      if (action === "stop") {
        await stop(run);
        const code = await waitFor(run, 10, signal);
        if (code === undefined) return report(run, code, " (sent ctrl+c, but it hasn't exited)");
        const result = await report(run, code, " after ctrl+c; its pane was closed");
        await close(run);
        runs.delete(run.id);
        return result;
      }
      const timeout = action === "wait" ? params.timeout_seconds ?? DEFAULT_TIMEOUT_S : 0;
      const code = (await stateOf(run)) === "finished" || timeout > 0 ? await waitFor(run, Math.max(timeout, 1), signal) : undefined;
      return report(run, code);
    },
  });
}
