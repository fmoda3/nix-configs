{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-claude-bridge";
  version = "0.13.4";

  src = fetchFromGitHub {
    owner = "elidickinson";
    repo = "pi-claude-bridge";
    tag = "v0.13.4";
    sha256 = "sha256-YApZGZhyrk3KciaXIlUHOINyz0E+0XcSIUXqyQJTOoQ=";
  };

  npmDepsHash = "sha256-744bkTATnfqT9K7nDT0xW4WWjrHSPw+5lxPHiKsg6B0=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
