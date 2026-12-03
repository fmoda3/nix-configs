{ config, lib, pkgs, ... }:
let
  cfg = config.my-home;
  rexAgents = import ../rex/agents.nix { inherit lib pkgs; };
  useRex = cfg.includeAI && cfg.rex.enable;
in
{
  programs.codex = {
    enable = cfg.includeAI;
    # Let codex write runtime state (e.g. project trust) into config.toml;
    # declared settings are merged in on activation and take precedence.
    mutableSettings = true;
    settings = {
      model = "gpt-6.2-sol";
      model_reasoning_effort = "medium";
      mcp_servers = {
        context7 = {
          url = "https://mcp.context7.com/mcp";
        };
        deepwiki = {
          url = "https://mcp.deepwiki.com/mcp";
        };
      };
    };
    hooks = lib.optionalAttrs useRex {
      SessionStart = rexAgents.sessionStartHooks {
        agent = "codex";
        inherit (cfg.rex) sessionNaming;
        extra.statusMessage = "Loading Rex terminal context";
      };
    };
    context = builtins.readFile ./config/AGENT.md;
  };

  # Codex prompts and skills are placed as files
  home = {
    file = {
      ".codex/prompts" = {
        source = ./config/prompts;
        recursive = true;
      };
    } // lib.optionalAttrs useRex {
      # Shared skills directory, also installed by the opencode and pi modules.
      ".agents/skills/rex/SKILL.md".source = rexAgents.skillFile cfg.rex.sessionNaming;
    };
  };
}
