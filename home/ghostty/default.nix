{ pkgs, config, ... }:
{
  programs.ghostty = {
    enable = true;
    enableZshIntegration = true;
    enableFishIntegration = true;
    package = if pkgs.stdenv.hostPlatform.isLinux then pkgs.ghostty else null;
    settings = {
      command = "${config.home.homeDirectory}/.nix-profile/bin/fish";
      theme = "catppuccin-frappe";
      font-family = "Terminess Nerd Font Mono";
      font-size = 14;
      notify-on-command-finish = "always";
      notify-on-command-finish-action = "bell,notify";
      notify-on-command-finish-after = "30s";
      # Not part of the upstream theme: derive the 256-color palette from it.
      palette-generate = true;
    };
  };

  # Rex imports this file too (Settings > Themes).
  xdg.configFile."ghostty/themes/catppuccin-frappe".source =
    "${pkgs.catppuccin.ghostty}/themes/catppuccin-frappe.conf";
}
