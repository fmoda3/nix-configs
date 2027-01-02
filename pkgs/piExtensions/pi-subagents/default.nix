{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-subagents";
  version = "2027-01-01";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-subagents";
    rev = "d165777918171a4977a5ca83f628f16f4c64ed73";
    sha256 = "sha256-y6tPqpSHeFIMUX1oSOIoDfqVgJsv3UNZr7dSrb/MmMc=";
  };

  npmDepsHash = "sha256-0Z2WsOHCTa8W1Gg9xDmtvv6cGyKsY9FUVmfBlWFf7DM=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
