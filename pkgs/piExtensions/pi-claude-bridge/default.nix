{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-claude-bridge";
  version = "0.13.2";

  src = fetchFromGitHub {
    owner = "elidickinson";
    repo = "pi-claude-bridge";
    tag = "v0.13.2";
    sha256 = "sha256-yL/A7+wm/l4smzi6HOXv3ocMLV6tqkw6Vyh/EOx/Iog=";
  };

  npmDepsHash = "sha256-CPwQO76XLihf2sSb5g1BeGKeVvBog7SrXEuNkFQNzQ0=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
