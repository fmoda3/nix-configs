{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-subagents";
  version = "2026-12-05";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-subagents";
    rev = "84735ce7dda0bcd0e720d45bcef6320b4bff3454";
    sha256 = "sha256-15a64S1ZqAzyrkB8saCBU5fq/jDq8c4rxXqBObp1QHw=";
  };

  npmDepsHash = "sha256-iUL7l5zEKAbkDPKf7ZbhWyQd/5xUgqw3+OpkLTMG1Yk=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
