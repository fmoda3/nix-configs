{ config, lib, pkgs, ... }:
let
  cfg = config.my-home;
  rexAgents = import ../rex/agents.nix { inherit lib pkgs; };
  useRex = cfg.includeAI && cfg.rex.enable;

  extraPackages = with pkgs; [
    # Bash
    bash-language-server
    # Elixir
    beamPackages.expert
    # Kotlin
    kotlin-lsp
    # Lua
    lua-language-server
    # Nix
    mcp-nixos
    nixd
    # Python
    pyright
    python3
    # Typescript
    typescript-language-server
  ];

  wrappedClaude = pkgs.symlinkJoin {
    pname = "claude-code-wrapped";
    version = pkgs.claude-code.version;
    paths = [ pkgs.claude-code ];
    buildInputs = [ pkgs.makeBinaryWrapper ];
    postBuild = ''
      wrapProgram $out/bin/claude \
        --prefix PATH : ${pkgs.lib.makeBinPath extraPackages} \
        --add-flags "--thinking-display summarized" \
        --add-flags "--allow-dangerously-skip-permissions"
    '';
  };

  statuslineDeps = with pkgs; [ bash jq git ];

  wrappedStatusline = pkgs.runCommand "claude-statusline"
    {
      nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
    } ''
    mkdir -p $out/bin
    makeWrapper ${./config/statusline.sh} $out/bin/statusline.sh \
      --prefix PATH : ${pkgs.lib.makeBinPath statuslineDeps}
  '';

  # COMMON
  commonEnv = {
    CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY = "1";
    CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS = "1";
  };

  commonStatusLine = {
    type = "command";
    command = "~/.claude/statusline.sh";
  };

  # pi's claude-bridge runs Claude Code headlessly with these user settings, and
  # pi's wrapper (home/pi) sets CLAUDE_CODE_ENTRYPOINT=pi-claude-bridge. Skip
  # hooks there: pi and Rex already handle sounds and Rex context.
  unlessPiBridge = command: ''[ "$CLAUDE_CODE_ENTRYPOINT" = pi-claude-bridge ] || ${command}'';
  guardHooks = map (entry: entry // {
    hooks = map (hook: hook // { command = unlessPiBridge hook.command; }) entry.hooks;
  });

  commonHooks = lib.mapAttrs (_: guardHooks) {
    Stop = [
      {
        matcher = "";
        hooks = [
          {
            type = "command";
            command = "afplay /System/Library/Sounds/Funk.aiff";
          }
        ];
      }
    ];
    Notification = [
      {
        matcher = "";
        hooks = [
          {
            type = "command";
            command = "afplay /System/Library/Sounds/Funk.aiff";
          }
        ];
      }
    ];
  };

  commonMcpServers = {
    context7 = {
      type = "http";
      url = "https://mcp.context7.com/mcp";
    };
    deepwiki = {
      type = "http";
      url = "https://mcp.deepwiki.com/mcp";
    };
    nixos = {
      command = "mcp-nixos";
    };
  };

  commonLspServers = {
    bash = {
      command = "bash-language-server";
      args = [ "start" ];
      extensionToLanguage = {
        ".sh" = "shellscript";
        ".bash" = "shellscript";
        ".bashrc" = "shellscript";
        ".bash_profile" = "shellscript";
        ".profile" = "shellscript";
      };
    };
    elixir = {
      command = "expert";
      args = [ "--stdio" ];
      extensionToLanguage = {
        ".ex" = "elixir";
        ".exs" = "elixir";
        ".eex" = "eex";
        ".leex" = "eex";
        ".heex" = "phoenix-heex";
        ".sface" = "surface";
        ".html.eex" = "html-eex";
        ".html.leex" = "html-eex";
      };
    };
    kotlin = {
      command = "kotlin-lsp";
      args = [ "--stdio" ];
      extensionToLanguage = {
        ".kt" = "kotlin";
        ".kts" = "kotlin";
      };
      startupTimeout = 120000;
    };
    lua = {
      command = "lua-language-server";
      extensionToLanguage = {
        ".lua" = "lua";
      };
    };
    nix = {
      command = "nixd";
      extensionToLanguage = {
        ".nix" = "nix";
      };
    };
    python = {
      command = "pyright-langserver";
      args = [ "--stdio" ];
      extensionToLanguage = {
        ".py" = "python";
        ".pyi" = "python";
      };
    };
    typescript = {
      command = "typescript-language-server";
      args = [ "--stdio" ];
      extensionToLanguage = {
        ".ts" = "typescript";
        ".tsx" = "typescriptreact";
        ".js" = "javascript";
        ".jsx" = "javascriptreact";
        ".mts" = "typescript";
        ".cts" = "typescript";
        ".mjs" = "javascript";
        ".cjs" = "javascript";
      };
    };
  };

  # WORK
  workEnv = commonEnv // {
    CLAUDE_CODE_USE_BEDROCK = "1";
    CLAUDE_CODE_SKIP_BEDROCK_AUTH = "1";
    ANTHROPIC_BEDROCK_BASE_URL = "https://llm-proxy.build.eng.toasttab.com/bedrock";
    ANTHROPIC_DEFAULT_FABLE_MODEL = "global.anthropic.claude-fable-5-2[1m]";
    ANTHROPIC_DEFAULT_OPUS_MODEL = "global.anthropic.claude-opus-5-5[1m]";
    ANTHROPIC_DEFAULT_SONNET_MODEL = "global.anthropic.claude-sonnet-5-5[1m]";
    ANTHROPIC_DEFAULT_HAIKU_MODEL = "global.anthropic.claude-haiku-5-5";
    CLAUDE_CODE_SUBAGENT_MODEL = "global.anthropic.claude-sonnet-5-5[1m]";
    CLAUDE_CODE_ENABLE_TELEMETRY = "1";
    OTEL_METRICS_EXPORTER = "otlp";
    OTEL_LOGS_EXPORTER = "otlp";
    OTEL_EXPORTER_OTLP_PROTOCOL = "http/protobuf";
    OTEL_EXPORTER_OTLP_ENDPOINT = "https://bedrock-otel-collector.build.eng.toasttab.com";
    OTEL_LOG_TOOL_DETAILS = "1";
    OTEL_METRICS_INCLUDE_SESSION_ID = "true";
    OTEL_RESOURCE_ATTRIBUTES = "department=engineering,team.id=paas,user_email=frank@toasttab.com,cost_center=default,organization=default";
  };

  workMcpServers = commonMcpServers // {
    atlassian = {
      type = "http";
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
      type = "http";
      url = "http://127.0.0.1:3845/mcp";
    };
  };

  workKnownMarketplaces = {
    "toast-marketplace" = {
      source = {
        source = "git";
        url = "git@github.toasttab.com:toasttab/claude-marketplace.git";
      };
    };
  };

  workEnabledPlugins = {
    "toast-developer@toast-marketplace" = true;
    "toast-backend-development@toast-marketplace" = true;
  };
in
{
  programs.claude-code = {
    enable = cfg.includeAI;
    package = wrappedClaude;
    settings = {
      hooks = commonHooks // lib.optionalAttrs useRex {
        # Guarded, so `rex skill status` reports this hook as "outdated".
        SessionStart = guardHooks (rexAgents.sessionStartHooks {
          agent = "claude";
          inherit (cfg.rex) sessionNaming;
        });
      };
      statusLine = commonStatusLine;
      teammateMode = "tmux";
      theme = "custom:catppuccin-frappe";
      skipAutoPermissionPrompt = true;
      skipDangerousModePermissionPrompt = true;
      lspRecommendationDisabled = true;
      showThinkingSummaries = true;
      # Keep autocompact near 1M instead of the newer ~400k "auto" default. This is
      # what /autocompact (or its "Keep 1M" notice) would save, but settings.json
      # is read-only here, so the choice must live in Nix or the notice repeats.
      modelSettings = lib.genAttrs
        [ "claude-fable-5-2" "claude-opus-5-5" "claude-sonnet-5-5" ]
        (_: { autoCompactWindow = 1000000; });
    } // lib.optionalAttrs (!cfg.isWork) {
      env = commonEnv;
    } // lib.optionalAttrs cfg.isWork {
      env = workEnv;
      apiKeyHelper = "${pkgs.toast.bedrock-llm-proxy}/bin/toastApiKeyHelper";
      otelHeadersHelper = "${pkgs.toast.bedrock-llm-proxy}/bin/otelHeadersHelper";
      extraKnownMarketplaces = workKnownMarketplaces;
      enabledPlugins = workEnabledPlugins;
    };

    mcpServers = commonMcpServers // lib.optionalAttrs cfg.isWork workMcpServers;
    lspServers = commonLspServers;
    agentsDir = ./config/agents;
    commandsDir = ./config/commands;
    context = ./config/CLAUDE.md;
    skills = ./config/skills;
    outputStyles = {
      direct = ./config/output-styles/direct.md;
    };
  };

  home = {
    file = {
      ".claude/statusline.sh" = {
        source = "${wrappedStatusline}/bin/statusline.sh";
        executable = true;
      };
      ".claude/conventions" = {
        source = ./config/conventions;
        recursive = true;
      };
      ".claude/themes" = {
        source = ./config/themes;
        recursive = true;
      };
    } // lib.optionalAttrs useRex {
      # programs.claude-code.skills is a directory path, so it can't merge.
      ".claude/skills/rex/SKILL.md".source = rexAgents.skillFile cfg.rex.sessionNaming;
    };
  };
}
