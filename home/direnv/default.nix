{ pkgs, ... }:
{
  programs.direnv = {
    enable = true;
    nix-direnv = {
      enable = true;
      # nix-direnv 3.2.0 touches the watched `.direnv/flake-profile-*.rc` on
      # every cached load, so every other direnv client (other shells, the
      # VS Code extension) reloads. Fixed upstream in
      # https://github.com/nix-community/nix-direnv/pull/790
      # Remove once a release newer than 3.2.0 lands in nixpkgs.
      # nix-direnv is a resholve derivation: the outer `src` is the inner
      # (unresholved) derivation, which is where the patch must be applied.
      package = pkgs.nix-direnv.overrideAttrs (old: {
        src = old.src.overrideAttrs (oldSrc: {
          patches = (oldSrc.patches or [ ]) ++ [
            (pkgs.fetchpatch {
              name = "nix-direnv-dont-refresh-gcroots.patch";
              url = "https://github.com/nix-community/nix-direnv/commit/94e4fe0c96eb995cc29725e09cd7168b8e7fe886.patch";
              hash = "sha256-nhIKPK3Mw6y3Ef5c0M51Pm1IAyeWPm1qeA++UXUfbY4=";
            })
          ];
        });
      });
    };
  };
}
