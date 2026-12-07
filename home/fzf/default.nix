{ pkgs, ... }:
{
  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
    enableFishIntegration = true;
    historyWidget.command = "";
    colors = pkgs.catppuccin.fzf.colors "frappe";
  };
}
