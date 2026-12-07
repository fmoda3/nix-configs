# Fetched with builtins.fetchTarball (not fetchFromGitHub) so the palette can
# be read at evaluation time without import-from-derivation.
{ lib }:
let
  version = "2025-08-01";
  rev = "5906cc369dd8207e063c0e6e2d27bd0c0b567cb8";
  src = builtins.fetchTarball {
    url = "https://github.com/catppuccin/starship/archive/${rev}.tar.gz";
    sha256 = "sha256-FLHjbClpTqaK4n2qmepCPkb8rocaAo3qeV4Zp1hia0g=";
  };
in
{
  inherit version src;
  # flavor -> starship palette (color name -> "#rrggbb")
  palette = flavor:
    (lib.importTOML "${src}/themes/${flavor}.toml").palettes."catppuccin_${flavor}";
}
