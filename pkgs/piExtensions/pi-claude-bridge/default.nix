{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-claude-bridge";
  version = "0.13.1";

  src = fetchFromGitHub {
    owner = "elidickinson";
    repo = "pi-claude-bridge";
    tag = "v0.13.1";
    sha256 = "sha256-9a2QELBNyFBof1NC7ZDf8YsGr15unSPo64vFy88FHU0=";
  };

  npmDepsHash = "sha256-CPwQO76XLihf2sSb5g1BeGKeVvBog7SrXEuNkFQNzQ0=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
