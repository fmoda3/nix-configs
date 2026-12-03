{ buildPiExtension }:

let
  src = fetchGit {
    url = "ssh://git@github.toasttab.com/toasttab/pi-toast.git";
    rev = "b1ef2b151a0f25489e65f555b14c1efd0687ff28";
    ref = "main";
    narHash = "sha256-EGn7t/UlwEgBzXzN0T/oOzV6Lf2p54STkNAZvO/vu1I=";
  };
in
buildPiExtension {
  pname = "pi-toast";
  version = "2026-12-03";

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
