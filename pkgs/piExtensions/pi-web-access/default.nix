{ buildPiExtension
, fetchFromGitHub
}:

buildPiExtension {
  pname = "pi-web-access";
  version = "2026-12-21";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-web-access";
    rev = "6c61f34733305c11d36a37fd0201cd5f11222060";
    sha256 = "sha256-OXdRaHRXu6lvlChcZuQME2xvTSpBLkZcMrghMmzoCI0=";
  };

  npmDepsFetcherVersion = 2;
  npmDepsHash = "sha256-b6AisCo5IUUHa7DgxAoSdgJpaVYvCr3pApccpu9G1zc=";
}
