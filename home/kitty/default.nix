{ pkgs, ... }:
{
  programs.kitty = {
    enable = true;
    font = {
      package = pkgs.nerdfonts;
      name = "SauceCodePro Nerd Font Mono";
    };
    settings = {
      bold_font = "auto";
      italic_font = "auto";
      bold_italic_font = "auto";
      font_size = 12;
      strip_trailing_spaces = "smart";
      enable_audio_bell = "no";
      term = "xterm-256color";
      macos_option_as_alt = "yes";
      scrollback_lines = 10000;
      window_padding_width = 4;
    };
    extraConfig = ''
      include ${pkgs.catppuccin.kitty}/themes/frappe.conf
    '';
  };
}
