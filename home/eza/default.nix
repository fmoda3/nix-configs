{ pkgs, ... }:
{
  programs.eza = {
    enable = true;
    icons = "auto";
    git = true;
  };

  # Catppuccin Frappe Blue theme
  xdg.configFile."eza/theme.yml".source =
    "${pkgs.catppuccin.eza}/themes/frappe/catppuccin-frappe-blue.yml";
}
