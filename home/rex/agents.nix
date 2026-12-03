# Agent integration for Rex, mirroring what `rex skill setup` installs (it
# can't write into the read-only, Nix-managed agent configs). The skill and
# hooks both defer to the rex CLI, so they stay current as Rex updates.
# Each agent module wires these in when my-home.rex.enable is set; check the
# result with `rex skill status`.
{ lib, pkgs }:
let
  # Rex omits the flag when session naming is on (the CLI default).
  sessionNamingFlag = sessionNaming:
    lib.optionalString (!sessionNaming) " --feature-session-naming=false";

  # Must match the stub Rex writes byte-for-byte, or status reports "outdated".
  skillStub = sessionNaming: ''
    ---
    name: rex
    description: Use the rex CLI to manage Rex sessions, open tabs, arrange panes, run commands, inspect terminal output, and control connected Rex apps.
    metadata:
      rex-stub: "2"
    ---
    <!-- Installed by "rex skill setup". Remove it with "rex skill remove". -->

    Run `rex __internal skill${sessionNamingFlag sessionNaming}` and follow the guide it prints. The guide comes from
    the installed Rex CLI, so it describes the commands available in that version.

    If the command fails, the installed Rex version predates the guide. Start with
    `rex whoami --json`, then use `rex --help` and `rex COMMAND --help`.
  '';
in
{
  # SKILL.md as a store file. Modules sharing ~/.agents/skills (Codex,
  # OpenCode, Pi) each install this same path, which merges cleanly.
  skillFile = sessionNaming:
    pkgs.writeText "rex-SKILL.md" (skillStub sessionNaming);

  # A SessionStart hook entry (Claude Code and Codex share the format).
  sessionStartHooks = { agent, sessionNaming, extra ? { } }: [
    {
      hooks = [
        ({
          type = "command";
          command = "/bin/sh -c 'rex __internal session-start --agent ${agent}${sessionNamingFlag sessionNaming} 2>/dev/null || true'";
          timeout = 5;
        } // extra)
      ];
    }
  ];
}
