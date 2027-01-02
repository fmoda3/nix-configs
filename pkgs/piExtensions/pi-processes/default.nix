{ buildPiExtension
, fetchFromGitHub
, fetchPnpmDeps
, nodejs
, pnpm_11
, pnpmConfigHook
}:

buildPiExtension rec {
  pname = "pi-processes";
  version = "2027-01-01";

  src = fetchFromGitHub {
    owner = "aliou";
    repo = "pi-processes";
    rev = "f6b41cad1cd8a9bc1838714991c0344689707928";
    sha256 = "sha256-vOgPhB73fQOqxIzXFYFvGl2r3/IODxGHZGZxeXU2bsA=";
  };

  pnpmDeps = fetchPnpmDeps {
    inherit pname version src;
    fetcherVersion = 4;
    hash = "sha256-Nik6/zAyxaIcBT5PqVLmFFRuoqHEsHTzEEyI56bdv6g=";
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
