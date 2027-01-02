{ callPackage
, beamMinimal28Packages
}:

let
  src = import ./src.nix;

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
