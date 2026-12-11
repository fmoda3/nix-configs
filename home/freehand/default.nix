{ config, lib, pkgs, ... }:
let
  cfg = config.my-home;

  freehandHome = "${config.home.homeDirectory}/.freehand";

  # Same servers as pi's commonMcpServers, in Freehand's `mcp_servers` shape.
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

  mcpServersJson = pkgs.writeText "freehand-mcp-servers.json" (builtins.toJSON mcpServers);
in
{
  config = lib.mkIf cfg.includeAI {
    home = {
      packages = [ pkgs.freehand ];

      file = {
        # Shared with pi: global instructions and prompt templates. Pi prompts
        # already use `description:` front matter and `$ARGUMENTS`, which is
        # exactly Freehand's user-command format.
        ".freehand/AGENTS.md".source = ../pi/config/AGENT.md;
        ".freehand/commands" = {
          source = ../pi/config/prompts;
          recursive = true;
        };
      };

      # Freehand rewrites config.json itself (/model, /effort, /theme, folder
      # trust answers) via an atomic replace, so it can't be a read-only store
      # symlink. Instead, merge the managed MCP servers into the existing file,
      # leaving every other key (and any servers added with `freehand mcp add`)
      # alone.
      activation.freehandMcpServers = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        config_file="${freehandHome}/config.json"
        if [ -n "''${DRY_RUN:-}" ]; then
          verboseEcho "Would merge managed MCP servers into $config_file"
        else
          mkdir -p "${freehandHome}"
          [ -s "$config_file" ] || echo '{}' > "$config_file"
          tmp="$(mktemp "${freehandHome}/.config.json.XXXXXX")"
          if ${lib.getExe pkgs.jq} --slurpfile servers ${mcpServersJson} \
              '.mcp_servers = ((.mcp_servers // {}) + $servers[0])' "$config_file" > "$tmp"; then
            mv "$tmp" "$config_file"
          else
            rm -f "$tmp"
            warnEcho "Could not update $config_file: it is not valid JSON"
          fi
        fi
      '';
    };
  };
}
