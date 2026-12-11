{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-subagents";
  version = "2026-12-10";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-subagents";
    rev = "06f61ab8897f60d60e821bd3a052718ade429593";
    sha256 = "sha256-a7bNVhvHLdsv5U9CBP60Bp3yGol429Aw1xG4Ej5TNcg=";
  };

  npmDepsHash = "sha256-iUL7l5zEKAbkDPKf7ZbhWyQd/5xUgqw3+OpkLTMG1Yk=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
