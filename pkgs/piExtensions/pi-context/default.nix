{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-context";
  version = "2026-12-16";

  src = fetchFromGitHub {
    owner = "ttttmr";
    repo = "pi-context";
    rev = "d59408c55482ff0d40755677ed6cc67cb0178699";
    sha256 = "sha256-PrRz+uHm28DRFc5vqbArqCMjU5CbZGAjrS4u97z4vJQ=";
  };

  prunePaths = [ ".github" ];
}
