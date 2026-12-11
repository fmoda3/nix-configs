{ buildPiExtension }:

let
  src = fetchGit {
    url = "ssh://git@github.toasttab.com/toasttab/pi-toast.git";
    rev = "6daedf4529c9b570445b9ab4b3f34639cdc3d542";
    ref = "main";
    narHash = "sha256-Kv1hcPuVx399vpsqo5JXvTLVfdJ1an0tQ/3OMf22Wb4=";
  };
in
buildPiExtension {
  pname = "pi-toast";
  version = "2026-12-11";

  inherit src;

  npmDepsHash = "sha256-rh0Qas/ySU338KE/ihb4f1hMIpm4RJtAb6N4nBs7kYU=";

  prunePaths = [
    ".github"
    "test"
  ];

  # fetchGit strips .git, so pi-toast's telemetry can't read its own commit
  # (pi_toast.commit). A detached HEAD holding the pinned rev is all it reads.
  postInstallCommands = ''
    mkdir -p "$out/.git"
    echo "${src.rev}" > "$out/.git/HEAD"
  '';
}
