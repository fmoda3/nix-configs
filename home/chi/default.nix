{ config, lib, pkgs, ... }:
let
  cfg = config.my-home;
  rexAgents = import ../rex/agents.nix { inherit lib pkgs; };

  extensions = with pkgs.chiExtensions; [
    chi-auto-router
    chi-status-dashboard
    chi-working-indicator
  ] ++ lib.optionals cfg.rex.enable [
    pkgs.chiExtensions.chi-orchestrate
    (pkgs.chiExtensions.chi-rex.override { inherit (cfg.rex) sessionNaming; })
  ];

  # Auto models are available via chi-auto-router; keep the physical default.
  settings = {
    extensions = map (extension: "${extension}/${extension.entryPoint}") extensions ++ [
      "+builtin:ask"
      "+builtin:processes"
      "+builtin:subagents"
    ];
    quietStartup = true;
    background = true;
    defaultProvider = "openai-codex";
    defaultModel = "gpt-6.2-sol";
    defaultTools = [
      "+codemode"
    ];
    theme = "catppuccin-frappe";
    tuiMode = "fullscreen";
  };

  mcpServers = {
    context7 = {
      url = "https://mcp.context7.com/mcp";
    };
    deepwiki = {
      url = "https://mcp.deepwiki.com/mcp";
    };
    nixos = {
      command = lib.getExe pkgs.mcp-nixos;
    };
  };

  keybindings = {
    "tui.input.newLine" = [ "shift+enter" "ctrl+j" ];
    "app.session.new" = "ctrl+shift+n";
    "app.session.tree" = "ctrl+shift+t";
    "app.session.fork" = "ctrl+shift+f";
    "app.session.resume" = "ctrl+shift+r";
    "tui.editor.cursorUp" = [ "up" "alt+k" ];
    "tui.editor.cursorDown" = [ "down" "alt+j" ];
    "tui.editor.cursorLeft" = [ "left" "alt+h" ];
    "tui.editor.cursorRight" = [ "right" "alt+l" ];
    "tui.editor.cursorWordLeft" = [ "alt+left" "alt+b" ];
    "tui.editor.cursorWordRight" = [ "alt+right" "alt+w" ];
  };
in
{
  # Not on the work profile: pkgs.chi fetches a private repo at eval time, so a
  # host whose SSH key can't read it would fail to evaluate.
  config = lib.mkIf (cfg.includeAI && !cfg.isWork) {
    home = {
      packages = [ pkgs.chi ];

      # Shared skills directory, also installed by the pi, codex and opencode modules.
      file = lib.optionalAttrs cfg.rex.enable {
        ".agents/skills/rex/SKILL.md".source = rexAgents.skillFile cfg.rex.sessionNaming;
      };
    };

    xdg.configFile = {
      "chi/settings.json".text = builtins.toJSON settings;
      "chi/mcp.json".text = builtins.toJSON { inherit mcpServers; };
      "chi/keybindings.json".text = builtins.toJSON keybindings;
      "chi/AGENTS.md".source = ./config/AGENT.md;
      "chi/prompts" = {
        source = ./config/prompts;
        recursive = true;
      };
      "chi/themes" = {
        source = ./config/themes;
        recursive = true;
      };
    };
  };
}
