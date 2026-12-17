{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-subagents";
  version = "2026-12-17";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-subagents";
    rev = "b6a9b33c48e45be1603d58bd8ea30031999bd81c";
    sha256 = "sha256-DRiCfG/MPL8twi2Z8dXZlAjMLGCQWXrgQf372a+xXzs=";
  };

  npmDepsHash = "sha256-iUL7l5zEKAbkDPKf7ZbhWyQd/5xUgqw3+OpkLTMG1Yk=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
