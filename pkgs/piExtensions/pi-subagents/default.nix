{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-subagents";
  version = "2026-12-17";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-subagents";
    rev = "f20348e9f7bc4aebd7646b7371714db10826cf24";
    sha256 = "sha256-W0aQBtdAo71FwAevEJhHBdq2NyEG2UtUVfHje0vg6y4=";
  };

  npmDepsHash = "sha256-iUL7l5zEKAbkDPKf7ZbhWyQd/5xUgqw3+OpkLTMG1Yk=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
