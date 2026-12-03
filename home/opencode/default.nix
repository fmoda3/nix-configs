{ config, lib, pkgs, ... }:
let
  cfg = config.my-home;
  rexAgents = import ../rex/agents.nix { inherit lib pkgs; };
  useRex = cfg.includeAI && cfg.rex.enable;
in
{
  # OpenCode has no command hooks, so Rex only provides the skill.
  # Shared skills directory, also installed by the codex and pi modules.
  home.file = lib.optionalAttrs useRex {
    ".agents/skills/rex/SKILL.md".source = rexAgents.skillFile cfg.rex.sessionNaming;
  };

  programs.opencode = {
    enable = cfg.includeAI;
    settings = {
      update = "disable";
      mcp.servers = {
        context7 = {
          type = "remote";
          url = "https://mcp.context7.com/mcp";
        };
        deepwiki = {
          type = "remote";
          url = "https://mcp.deepwiki.com/mcp";
        };
      };
    };
    cli = {
      theme.name = "catppuccin-frappe";
    };
    validateFiles = {
      config = true;
      cli = true;
    };
    context = ./config/AGENT.md;
    agents = ./config/agents;
    commands = ./config/commands;
  };
}
