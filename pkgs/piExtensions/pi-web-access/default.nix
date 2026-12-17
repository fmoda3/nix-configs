{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-web-access";
  version = "2026-12-17";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-web-access";
    rev = "33ee3567650038168ddca0ecaa42e8177eaec29a";
    sha256 = "sha256-9ObBLnQFzfvq/3s27RGeW+VXwaK5x5Sz9wI8ihLWpRw=";
  };

  npmDepsFetcherVersion = 2;
  npmDepsHash = "sha256-g95Nhq4Tqyz8GXqZ6CT7pypOMsloPNjL17JD9kqK5yA=";
}
