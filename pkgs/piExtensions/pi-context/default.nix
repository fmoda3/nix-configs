{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-context";
  version = "2026-12-25";

  src = fetchFromGitHub {
    owner = "ttttmr";
    repo = "pi-context";
    rev = "8552dbb8f5983aa90e4a5eca6110f5327320d190";
    sha256 = "sha256-o4I1gZvDwGRLEWaqi/Y099Xui/CroWvplppzOX3Q4YE=";
  };

  prunePaths = [ ".github" ];
}
