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
    rev = "0bf01bf99e511c472bf029f7c90c7a18b9cf3767";
    sha256 = "sha256-H4iuakB//ZkpMbCgr1O4TWVmN55eRXq2e15W0H3bpuM=";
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
