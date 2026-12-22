{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-claude-bridge";
  version = "0.13.3";

  src = fetchFromGitHub {
    owner = "elidickinson";
    repo = "pi-claude-bridge";
    tag = "v0.13.3";
    sha256 = "sha256-PtyAv+KSbL4ruNv0q1mEo0FkwCpPeutc+ocAudcduRY=";
  };

  # Request 1M context for Opus 5.6 and Sonnet 5.6. Drop once this is released:
  # https://github.com/elidickinson/pi-claude-bridge/pull/335
  patches = [ ./opus-sonnet-5-6-1m-context.patch ];

  npmDepsHash = "sha256-CPwQO76XLihf2sSb5g1BeGKeVvBog7SrXEuNkFQNzQ0=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
