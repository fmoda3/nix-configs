{ buildPiExtension
, fetchFromGitHub
, fetchPnpmDeps
, nodejs
, pnpm_11
, pnpmConfigHook
}:

buildPiExtension rec {
  pname = "pi-processes";
  version = "2026-12-02";

  src = fetchFromGitHub {
    owner = "aliou";
    repo = "pi-processes";
    rev = "42180ebed42fe8beb5b3c7ebdad88bc04bb8ff48";
    sha256 = "sha256-N42lBYw9ahZ4P0MLY6rZS2kcoo8MWKa312u242O5UPc=";
  };

  pnpmDeps = fetchPnpmDeps {
    inherit pname version src;
    fetcherVersion = 4;
    hash = "sha256-9zOIul2cj2BbHyQGLpQXYCEkeaO2tD9EqoumgeDSdCg=";
    pnpm = pnpm_11;
  };

  nativeBuildInputs = [
    nodejs
    pnpmConfigHook
    pnpm_11
  ];

  env.npm_config_manage_package_manager_versions = "false";

  prunePaths = [
    ".github"
    ".changeset"
    ".husky"
  ];
}
