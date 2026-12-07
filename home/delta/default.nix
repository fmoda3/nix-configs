{ pkgs, ... }:
{
  programs.delta = {
    enable = true;
    enableGitIntegration = true;
    options = {
      features = "catppuccin-frappe";
      line-numbers = true;
      navigate = true;
    };
  };

  # Defines the [delta "catppuccin-<flavor>"] features used above.
  programs.git.includes = [
    { path = "${pkgs.catppuccin.delta}/catppuccin.gitconfig"; }
  ];
}
