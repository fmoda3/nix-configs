{ buildPiExtension
, fetchFromGitHub
, fetchPnpmDeps
, nodejs
, pnpm_11
, pnpmConfigHook
}:

buildPiExtension rec {
  pname = "pi-processes";
  version = "2026-12-25";

  src = fetchFromGitHub {
    owner = "aliou";
    repo = "pi-processes";
    rev = "4d6448eb23c42021d1e85f1a35f3f5a76dbd5baf";
    sha256 = "sha256-B6pbtkVV5P7Sg1YNS6Yr2N66n83vWBHMK+zfRCp1NF4=";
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
