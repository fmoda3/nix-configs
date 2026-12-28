{ callPackage
, beamMinimal28Packages
}:

let
  # Private repo: fetched at eval time over SSH, with the evaluating user's key.
  src = fetchGit {
    url = "ssh://git@github.com/fmoda3/chi.git";
    rev = "f66b9a7ed213a3d4bdf79cff10474afde1a9bf94";
    ref = "main";
    narHash = "sha256-FPuiDb7ApQXDpfHdlDcYN8lln5LqGciZ+hfzJSlA6D0=";
  };

  # Keep the toolchain in sync with upstream's flake.nix.
  elixir = beamMinimal28Packages.elixir_1_20;
  beamPackages = beamMinimal28Packages.overrideScope (_final: _prev: { inherit elixir; });

  # Upstream owns the native dependency pins, version, and Mix deps hash.
  chi = callPackage "${src}/nix/package.nix" { inherit beamPackages; };
in
chi.overrideAttrs (prev: {
  passthru = (prev.passthru or { }) // {
    tests.release-smoke = callPackage "${src}/nix/release-smoke.nix" { inherit chi elixir; };
  };

  meta = prev.meta // {
    homepage = "https://github.com/fmoda3/chi";
  };
})
