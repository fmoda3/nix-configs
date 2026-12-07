# Fetched with builtins.fetchTarball (not fetchFromGitHub) so the theme can
# be read at evaluation time without import-from-derivation.
{ lib }:
let
  version = "2026-06-28";
  rev = "7508f8141286fb95249100a2b5325960320dcf32";
  src = builtins.fetchTarball {
    url = "https://github.com/catppuccin/fzf/archive/${rev}.tar.gz";
    sha256 = "sha256-A6X0TyzET1HbcCv4tlUvhMr6IguRYA9GYqWDKY7XeMg=";
  };

  # Collects every --color=k:v,k:v flag in the script:
  #   --color=bg+:#414559,bg:#303446 ... -> { "bg+" = "#414559"; bg = "#303446"; ... }
  parseColors = text:
    let
      flags = lib.concatMap (m: lib.splitString "," (lib.head m))
        (lib.filter lib.isList (builtins.split "--color=([^ \\\"]+)" text));
      toPair = flag:
        let parts = lib.splitString ":" flag;
        in lib.nameValuePair (lib.head parts) (lib.toLower (lib.concatStringsSep ":" (lib.tail parts)));
    in
    lib.listToAttrs (map toPair flags);
in
{
  inherit version src;
  # flavor -> programs.fzf.colors attrset
  colors = flavor: parseColors (builtins.readFile "${src}/themes/catppuccin-fzf-${flavor}.sh");
}
