/**
 * Rex integration for pi.
 *
 * Pi has no SessionStart hook config, so this extension plays the role of the
 * hook that `rex skill setup` installs for Claude Code and Codex: on session
 * start it asks the rex CLI for the context of the current Rex terminal and
 * adds it to the system prompt as a <rex> section.
 *
 * It also labels Pi's own Rex pane with the Pi session name (`/name`). The
 * pane, not the Rex session, is one-to-one with a Pi: a Rex session groups
 * tabs that may each run their own Pi. A set_session_name tool lets the model
 * name the session after its task, so panes get labels without `/name`; it
 * never replaces a name the user set.
 *
 * /rex-diff opens the working copy's diff in a new Rex tab, and /rex-shell
 * opens a shell beside Pi's pane, both in the session's directory.
 *
 * The rex CLI prints nothing outside a Rex terminal, so this is a no-op there.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

// Substituted at build time (pkgs/piExtensions/pi-rex); must match the flag
// in the rex skill stub.
const SESSION_NAMING = "@sessionNaming@";

const SECTION = "rex";

// Rex rejects pane labels longer than this.
const MAX_LABEL = 128;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** A name worth showing: set by someone, and not just an ID. Pure. */
export function readableName(name: string | undefined): string {
  const trimmed = name?.trim() ?? "";
  return UUID.test(trimmed) ? "" : trimmed.slice(0, MAX_LABEL);
}

/** The session ID in `rex whoami --json` output for this block. Pure. */
export function sessionFromWhoami(stdout: string, block: string): string | undefined {
  try {
    const parsed = JSON.parse(stdout) as { session_id?: unknown; block_id?: unknown };
    const session = parsed.session_id;
    return parsed.block_id === block && typeof session === "string" && session.startsWith("session:")
      ? session
      : undefined;
  } catch {
    return undefined;
  }
}

/** The label to give the pane, or undefined to leave it alone. Pure. */
export function nextPaneLabel(
  name: string | undefined,
  applied: string | undefined,
): string | undefined {
  const wanted = readableName(name);
  // Never clear a label Pi didn't set: it may be the user's.
  if (!wanted && applied === undefined) return undefined;
  // An empty label restores Rex's default.
  return wanted === (applied ?? "") ? undefined : wanted;
}

/**
 * Whether the model may (re)name the session: only while it has no readable
 * name, or still has the one the model gave it. Pure.
 */
export function canModelName(
  current: string | undefined,
  setByModel: string | undefined,
): boolean {
  return !readableName(current) || current === setByModel;
}

// Picks jj or git in the pane, so Pi needn't know; extra args go to the diff.
const DIFF_SCRIPT =
  'if jj root >/dev/null 2>&1; then exec jj --no-pager diff "$@"; else exec git --no-pager diff "$@"; fi';

const SPLITS = ["below", "right", "left", "above"] as const;

/** `rex` argv for /rex-diff: a Diff tab that stays open. Pure. */
export function diffArgv(block: string, cwd: string, args: string): string[] {
  const extra = args.split(/\s+/).filter(Boolean);
  return [
    "window", "new", "-s", block, "Diff", "-c", cwd, "--keep-open", "--json",
    "--", "sh", "-c", DIFF_SCRIPT, "sh", ...extra,
  ];
}

/** `rex` argv for /rex-shell, or an error for an unknown direction. Pure. */
export function shellArgv(
  block: string,
  cwd: string,
  args: string,
): { argv: string[] } | { error: string } {
  const direction = args.trim() || "below";
  if (!(SPLITS as readonly string[]).includes(direction)) {
    return { error: `Unknown direction "${direction}": use ${SPLITS.join(", ")}` };
  }
  return {
    argv: ["split", "-s", block, "-b", block, `--split=${direction}`, "-c", cwd, "--json"],
  };
}

export default function rex(pi: ExtensionAPI) {
  let context: string | undefined;
  // The pane label Pi last set, so it only resets labels of its own.
  let appliedLabel: string | undefined;
  // The session name the model last set, to tell it from the user's.
  let modelName: string | undefined;

  const block = process.env.REX_BLOCK;
  // Only the Pi in the pane: subagent children inherit REX_BLOCK but write
  // to logs or pipes, and name their own sessions after their task.
  const inPane = Boolean(block) && Boolean(process.stdout.isTTY);

  const syncPaneLabel = async (name: string | undefined) => {
    if (!inPane || !block) return;
    // Rex 1.0 stopped setting REX_SESSION; a block ID selects its session.
    const session = process.env.REX_SESSION || block;
    const label = nextPaneLabel(name, appliedLabel);
    if (label === undefined) return;
    try {
      const result = await pi.exec(
        "rex",
        [
          "api",
          "call",
          "-s",
          session,
          "session.set_block_label",
          JSON.stringify({ block_id: block, label }),
        ],
        { timeout: 5000 },
      );
      if (result.code === 0) appliedLabel = label || undefined;
    } catch {
      // rex missing or unreachable: leave the label alone.
    }
  };

  if (inPane) {
    pi.registerTool({
      name: "set_session_name",
      label: "Name Session",
      description:
        "Name this Pi session after the user's task. The name labels this Rex pane and the session in /resume. It never replaces a name the user set.",
      promptSnippet: "Name this Pi session (and its Rex pane) after the task",
      promptGuidelines: [
        "Call set_session_name once the user's first request identifies the work, with a 2-6 word title of the task (e.g. 'Fix login redirect'), and again only if the task changes. Do not call set_session_name for greetings or vague requests.",
      ],
      parameters: Type.Object({
        name: Type.String({ description: "Short title of the task, 2-6 words" }),
      }),
      async execute(_id, params) {
        const name = readableName(params.name);
        const current = pi.getSessionName();
        const text = (msg: string) => ({
          content: [{ type: "text" as const, text: msg }],
          details: { name: current },
        });
        if (!name) return text("Not renamed: the name is empty or an ID.");
        if (!canModelName(current, modelName)) {
          return text(`Not renamed: the user named this session "${current}".`);
        }
        modelName = name;
        pi.setSessionName(name);
        return text(`Session named "${name}".`);
      },
    });
  }

  if (block) {
    const runRex = async (
      argv: string[],
      ctx: { ui: { notify(msg: string, level: "info" | "error"): void } },
    ) => {
      try {
        const result = await pi.exec("rex", argv, { timeout: 10000 });
        if (result.code !== 0) {
          ctx.ui.notify(`rex failed: ${(result.stderr || result.stdout).trim()}`, "error");
        }
      } catch (error) {
        ctx.ui.notify(`rex failed: ${String(error)}`, "error");
      }
    };

    pi.registerCommand("rex-diff", {
      description: "Open the working copy's diff (jj or git) in a new Rex tab; args go to the diff",
      handler: (args, ctx) =>
        runRex(diffArgv(block, ctx.sessionManager.getCwd(), args), ctx),
    });

    pi.registerCommand("rex-shell", {
      description: "Open a shell beside Pi in Rex (below, right, left, or above)",
      getArgumentCompletions: (prefix: string) => {
        // No suggestion once complete, so one Enter runs the command.
        const items = SPLITS.filter((s) => s.startsWith(prefix) && s !== prefix).map((s) => ({
          value: s,
          label: s,
        }));
        return items.length > 0 ? items : null;
      },
      handler: async (args, ctx) => {
        const built = shellArgv(block, ctx.sessionManager.getCwd(), args);
        if ("error" in built) return ctx.ui.notify(built.error, "error");
        await runRex(built.argv, ctx);
      },
    });
  }

  pi.on("session_info_changed", (event) => syncPaneLabel(event.name));

  pi.on("session_shutdown", async (event) => {
    // The pane returns to a shell; other reasons get a session_start next.
    if (event.reason === "quit") await syncPaneLabel(undefined);
  });

  pi.on("session_start", async (_event, ctx) => {
    context = undefined;
    // A resumed or forked session's existing name counts as the user's.
    modelName = undefined;
    if (!process.env.REX_BLOCK) return;

    // Rex 1.0 stopped setting REX_SESSION, but extensions such as
    // pi-subagents (machine: "local") still use it to find this Rex session.
    // Remove once https://github.com/nicobailon/pi-subagents/issues/3404 is fixed.
    if (!process.env.REX_SESSION) {
      try {
        const result = await pi.exec("rex", ["whoami", "--json"], { timeout: 5000 });
        const session =
          result.code === 0 ? sessionFromWhoami(result.stdout, process.env.REX_BLOCK) : undefined;
        if (session) process.env.REX_SESSION = session;
      } catch {
        // rex missing or unreachable: extensions see no Rex session.
      }
    }

    await syncPaneLabel(ctx.sessionManager.getSessionName());

    try {
      const result = await pi.exec(
        "rex",
        [
          "__internal",
          "session-start",
          "--agent",
          "pi",
          `--feature-session-naming=${SESSION_NAMING}`,
        ],
        { timeout: 5000 },
      );
      const output = result.stdout.trim();
      if (result.code === 0 && output) context = output;
    } catch {
      // rex missing or unreachable: leave the prompt alone.
    }
  });

  pi.on("before_agent_start", (event) => {
    const sections = event.systemPromptOptions.sections;
    if (context) {
      sections[SECTION] = context;
    } else {
      delete sections[SECTION];
    }
  });
}
