{
  imports = [
    ../../home
    "${import ../../pkgs/chi/src.nix}/nix/home-manager.nix"
  ];

  services.chi-node.enable = true;

  my-home = {
    includeAI = true;
    includeFonts = true;
    useNeovim = true;
  };

  home.stateVersion = "21.05";
}
