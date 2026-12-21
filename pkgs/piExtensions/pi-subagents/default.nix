{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-subagents";
  version = "2026-12-21";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-subagents";
    rev = "5d9cde8aec8f0ab44a4716f9b0ee2d4c9af2ffb0";
    sha256 = "sha256-1h+xevETS0Y8nYGtQIysZRs3AtcZd6a5YTZURcTMuLo=";
  };

  npmDepsHash = "sha256-2AYwgVIxZsdepjhjYa1k+B+MShkohgt2fMDRpcRmqtk=";
  npmFlags = [ "--omit=dev" ];

  prunePaths = [ ".github" ];
}
