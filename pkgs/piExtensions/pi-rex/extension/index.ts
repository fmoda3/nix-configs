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
 * tabs that may each run their own Pi.
 *
 * The rex CLI prints nothing outside a Rex terminal, so this is a no-op there.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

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

export default function rex(pi: ExtensionAPI) {
  let context: string | undefined;
  // The pane label Pi last set, so it only resets labels of its own.
  let appliedLabel: string | undefined;

  const syncPaneLabel = async (name: string | undefined) => {
    const block = process.env.REX_BLOCK;
    if (!block) return;
    // Rex 1.0 stopped setting REX_SESSION; a block ID selects its session.
    const session = process.env.REX_SESSION || block;
    // Only the Pi in the pane: subagent children inherit REX_BLOCK but write
    // to logs or pipes, and name their own sessions after their task.
    if (!process.stdout.isTTY) return;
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

  pi.on("session_info_changed", (event) => syncPaneLabel(event.name));

  pi.on("session_shutdown", async (event) => {
    // The pane returns to a shell; other reasons get a session_start next.
    if (event.reason === "quit") await syncPaneLabel(undefined);
  });

  pi.on("session_start", async (_event, ctx) => {
    context = undefined;
    if (!process.env.REX_BLOCK) return;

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
