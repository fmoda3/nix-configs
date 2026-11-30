{ buildPiExtension }:

let
  src = fetchGit {
    url = "ssh://git@github.toasttab.com/toasttab/pi-toast.git";
    rev = "9ebcee7c44e7cc6c22f5fb660457ecdf5aedfe9a";
    ref = "main";
    narHash = "sha256-Oi8gGdPQwJ599ZrjMjGwlJjbGzU4fwpSE0DokP4LSvU=";
  };
in
buildPiExtension {
  pname = "pi-toast";
  version = "2026-11-25";

  inherit src;

  npmDepsHash = "sha256-jWDI5pr32OozdNVsbxGPla2Y1hvyN8CR33eGVvGJG9w=";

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
