# Fetched with builtins.fetchTarball (not fetchFromGitHub) so the palette can
# be read at evaluation time without import-from-derivation.
{ lib }:
let
  version = "2026-03-21";
  rev = "07d02aa110ef9eb7e7427afca5c73ba9cf7f8ebd";
  src = builtins.fetchTarball {
    url = "https://github.com/catppuccin/palette/archive/${rev}.tar.gz";
    sha256 = "sha256-hsy+GhuM4MSjnwGq1YJSLBFIbVm67SSdPRgObP00mxw=";
  };
  raw = lib.importJSON "${src}/palette.json";
in
{
  inherit version src;
  # flavor -> color name -> "#rrggbb", e.g. pkgs.catppuccin.palette.colors.frappe.mauve
  colors = lib.mapAttrs
    (_: flavor: lib.mapAttrs (_: color: color.hex) flavor.colors)
    (removeAttrs raw [ "version" ]);
}
