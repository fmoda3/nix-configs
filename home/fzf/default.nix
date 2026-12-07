{
  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
    enableFishIntegration = true;
    historyWidget.command = "";
    # Has Catppuccin theme support
    colors = {
      # Catppuccin Frappe colors
      "bg+" = "#414559";
      "bg" = "#303446";
      "spinner" = "#f2d5cf";
      "hl" = "#e78284";
      "fg" = "#c6d0f5";
      "header" = "#e78284";
      "info" = "#ca9ee6";
      "pointer" = "#f2d5cf";
      "marker" = "#babbf1";
      "fg+" = "#c6d0f5";
      "prompt" = "#ca9ee6";
      "hl+" = "#e78284";
      "selected-bg" = "#51576d";
      "border" = "#737994";
      "label" = "#c6d0f5";
    };
  };
}
