{ config, lib, pkgs, ... }:
let
  cfg = config.my-home.rex;

  # Rex is installed as a macOS app outside of Nix (like Ghostty on darwin);
  # Nix only manages its config. "Current" tracks the installed server version.
  rexBinDir = "${config.home.homeDirectory}/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS";
  rexCli = "${rexBinDir}/rex";
  rexSocket = "unix://${config.home.homeDirectory}/Library/Application%20Support/rex/server.sock";

  # The app doesn't put `rex` on PATH, but its agent skill and hooks call it
  # by name. Prefer the REX_BIN_DIR that Rex sets in its terminals.
  rexWrapper = pkgs.writeShellScriptBin "rex" ''
    exec "''${REX_BIN_DIR:-${rexBinDir}}/rex" "$@"
  '';
in
{
  options.my-home.rex = {
    enable = lib.mkOption {
      description = "Rex config and agent integration (see ./agents.nix).";
      type = lib.types.bool;
      default = pkgs.stdenv.hostPlatform.isDarwin;
    };
    sessionNaming = lib.mkOption {
      # Off: a Rex session holds several tabs, each possibly running its own
      # agent, so agents would fight over the one session label. pi-rex labels
      # its own pane with the Pi session name instead.
      description = "Have agents rename the Rex session after their task.";
      type = lib.types.bool;
      default = false;
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ rexWrapper ];

    # init.lua and the files it requires.
    xdg.configFile."rex" = {
      source = ./config;
      recursive = true;
      # Reload a running Rex after switch; harmless if Rex isn't running.
      onChange = ''
        if [ -x "${rexCli}" ]; then
          "${rexCli}" -S '${rexSocket}' config reload >/dev/null 2>&1 || true
        fi
      '';
    };

    # Working/done/error status for commands run at the fish prompt.
    xdg.configFile."fish/conf.d/rex-status.fish".source = ./status.fish;

    # Rex app settings (Settings window), stored in macOS defaults. These keys
    # are undocumented; move them to rex.set in init.lua once Rex supports it.
    # The theme is not managed here: import
    # ~/.config/ghostty/themes/catppuccin-frappe via Settings > Themes instead.
    targets.darwin.defaults."com.superlogical.rex" = {
      "Workspace.terminalStartupCommand" = "${config.home.homeDirectory}/.nix-profile/bin/fish";
      "Workspace.terminalFontName" = "Terminess Nerd Font Mono";
      "Workspace.terminalFontPointSize" = 14;
    };
  };
}
