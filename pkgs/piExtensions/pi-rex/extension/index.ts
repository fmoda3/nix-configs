/**
 * Rex integration for pi.
 *
 * Pi has no SessionStart hook config, so this extension plays the role of the
 * hook that `rex skill setup` installs for Claude Code and Codex: on session
 * start it asks the rex CLI for the context of the current Rex terminal and
 * adds it to the system prompt as a <rex> section.
 *
 * The rex CLI prints nothing outside a Rex terminal, so this is a no-op there.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Substituted at build time (pkgs/piExtensions/pi-rex); must match the flag
// in the rex skill stub.
const SESSION_NAMING = "@sessionNaming@";

const SECTION = "rex";

export default function rex(pi: ExtensionAPI) {
  let context: string | undefined;

  pi.on("session_start", async () => {
    context = undefined;
    if (!process.env.REX_BLOCK) return;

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
