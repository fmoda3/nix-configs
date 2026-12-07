{ stdenvNoCC
, fetchFromGitHub
}:
stdenvNoCC.mkDerivation {
  pname = "catppuccin-ghostty";
  version = "2026-11-14";

  src = fetchFromGitHub {
    owner = "catppuccin";
    repo = "ghostty";
    rev = "92b40c1137b647bdc21f999c098d19d3f59a0227";
    sha256 = "sha256-Heq2TMby/wFGt3pany9cQlnbvQD2+5qtnFxbZKpwkcI=";
  };

  installPhase = ''
    mkdir -p $out/themes
    cp -r themes/* $out/themes
  '';
}
