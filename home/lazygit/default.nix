{ pkgs, ... }:
let
  # Catppuccin Frappe, from the official palette
  c = pkgs.catppuccin.palette.colors.frappe;
in
{
  programs.lazygit = {
    enable = true;
    settings = {
      theme = {
        activeBorderColor = [ c.blue "bold" ];
        inactiveBorderColor = [ c.subtext0 ];
        optionsTextColor = [ c.blue ];
        selectedLineBgColor = [ c.surface0 ];
        cherryPickedCommitBgColor = [ c.surface1 ];
        cherryPickedCommitFgColor = [ c.blue ];
        unstagedChangesColor = [ c.red ];
        defaultFgColor = [ c.text ];
        searchingActiveBorderColor = [ c.yellow ];
      };
      authorColors = {
        "*" = c.lavender;
      };
    };
  };
}
