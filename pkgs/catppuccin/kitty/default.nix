{ stdenvNoCC
, fetchFromGitHub
}:
stdenvNoCC.mkDerivation {
  pname = "catppuccin-kitty";
  version = "2026-11-15";

  src = fetchFromGitHub {
    owner = "catppuccin";
    repo = "kitty";
    rev = "177d447f0c3626959ef001b4605f5d844541fd63";
    sha256 = "sha256-bAu8gkP8lIXmg1+4xh5kSt2WIFJ5rhxGssVn9pxcyww=";
  };

  installPhase = ''
    mkdir -p $out/themes
    cp -r themes/* $out/themes
  '';
}
