{ buildPiExtension
, fetchFromGitHub
, fetchPnpmDeps
, nodejs
, pnpm_11
, pnpmConfigHook
}:

buildPiExtension rec {
  pname = "pi-processes";
  version = "2026-12-13";

  src = fetchFromGitHub {
    owner = "aliou";
    repo = "pi-processes";
    rev = "09b2d54b3e75cbfbe446a6b79101cde885684fc7";
    sha256 = "sha256-hwVipr3E2W+zAkmm7n16Z4gi3cFesagBBn9xj6Im7Hs=";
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
