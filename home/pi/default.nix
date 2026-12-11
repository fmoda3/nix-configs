{ config, lib, pkgs, ... }:
let
  cfg = config.my-home;
  rexAgents = import ../rex/agents.nix { inherit lib pkgs; };

  extraPackages = with pkgs; [
    mcp-nixos
    python3
  ];

  wrappedPi = pkgs.symlinkJoin {
    name = "pi-coding-agent-wrapped";
    paths = [ pkgs.pi-coding-agent ];
    buildInputs = [ pkgs.makeBinaryWrapper ];
    postBuild = ''
      wrapProgram $out/bin/pi \
        --prefix PATH : ${pkgs.lib.makeBinPath extraPackages} \
        --set POWERLINE_NERD_FONTS 1 \
        --set PI_SUBAGENT_PI_BINARY $out/bin/pi \
        --set CLAUDE_CODE_ENTRYPOINT pi-claude-bridge # Claude hooks skip on this (home/claude-code)
    '';
  };

  settings = {
    quietStartup = true;
    radiusIntroShown = true;
    defaultProvider = if cfg.isWork then "toast" else "claude-bridge";
    defaultModel = if cfg.isWork then "auto-claude" else "claude-opus-5-5";
    defaultTools = [
      "+codemode"
    ];
    showCacheMissNotices = true;
    theme = "catppuccin-frappe";
    terminal = {
      showTerminalProgress = true;
    };
    tuiMode = "fullscreen";
  };

  commonMcpServers = {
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

  extensions = with pkgs.piExtensions; [
    pi-ask
    pi-auto-router
    pi-context
    pi-notify
    pi-orchestrate
    pi-status-dashboard
    pi-processes
    pi-working-indicator
    pi-subagents
    pi-tasks
    pi-web-access
  ];

  personalExtensions = with pkgs.piExtensions; [
    pi-claude-bridge
  ];

  # Pi has no hook config; pi-rex injects the Rex session-start context.
  rexExtensions = lib.optionals cfg.rex.enable [
    (pkgs.piExtensions.pi-rex.override { inherit (cfg.rex) sessionNaming; })
  ];

  workExtensions = with pkgs.piExtensions; [
    pi-toast
    pi-toast-plugins
  ];

  workMcpServers = {
    atlassian = {
      url = "https://mcp.atlassian.com/v1/mcp";
    };
    buffet = {
      command = "npx";
      args = [
        "--registry=https://artifactory.eng.toasttab.com/artifactory/api/npm/toast_npm/"
        "@toasttab/buffet-mcp-server@next"
      ];
    };
    figma = {
      url = "http://127.0.0.1:3845/mcp";
    };
  };

  mcpConfig = {
    mcpServers = commonMcpServers // lib.optionalAttrs cfg.isWork workMcpServers;
  };
in
{
  config = lib.mkIf cfg.includeAI {
    home = {
      packages = [ wrappedPi ];

      file = {
        ".pi/agent/settings.json" = {
          text = builtins.toJSON settings;
        };
        ".pi/agent/mcp.json" = {
          text = builtins.toJSON mcpConfig;
        };
        ".pi/agent/keybindings.json" = {
          text = builtins.toJSON keybindings;
        };
        ".pi/agent/AGENTS.md" = {
          source = ./config/AGENT.md;
        };
        ".pi/agent/prompts" = {
          source = ./config/prompts;
          recursive = true;
        };
        ".pi/agent/themes" = {
          source = ./config/themes;
          recursive = true;
        };
        ".pi/agent/agents" = {
          source = ./config/agents;
          recursive = true;
        };
      } // lib.optionalAttrs (!cfg.isWork) {
        ".pi/agent/claude-bridge.json" = {
          text = builtins.toJSON {
            provider = {
              plan = "max";
              longContextExtraUsage = false;
              pathToClaudeCodeExecutable = "${config.programs.claude-code.package}/bin/claude";
            };
          };
        };
      } // builtins.listToAttrs (map
        (extension: {
          name = ".pi/agent/extensions/${lib.getName extension}";
          value = {
            source = extension;
          };
        })
        (extensions ++ rexExtensions ++ (if cfg.isWork then workExtensions else personalExtensions)))
      // lib.optionalAttrs cfg.rex.enable {
        # Shared skills directory, also installed by the codex and opencode modules.
        ".agents/skills/rex/SKILL.md".source = rexAgents.skillFile cfg.rex.sessionNaming;
      };
    };
  };
}
