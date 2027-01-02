{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-web-access";
  version = "2026-12-31";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-web-access";
    rev = "2da3371ac8f83ac2f530263ba148968ed3a7207b";
    sha256 = "sha256-FI9gsKORd9AlN/7aKbkxnlYDIoyTUl9jYUtFIXxRYuE=";
  };

  npmDepsFetcherVersion = 2;
  npmDepsHash = "sha256-lQKkW0Um3zmZBKwP796WBgKAN5A8GIpMmuZRursm9wQ=";
}
