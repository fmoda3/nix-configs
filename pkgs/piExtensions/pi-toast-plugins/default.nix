{ buildPiExtension }:

# The Toast Claude Code plugin marketplace, which ships a pi bridge extension
# (extensions/pi-toast-plugins) declared through package.json's `pi.extensions`,
# so pi loads it from the repository root and the bridge finds plugins/ beside it.
buildPiExtension {
  pname = "pi-toast-plugins";
  version = "2026-12-03";

  src = fetchGit {
    url = "ssh://git@github.toasttab.com/toasttab/claude-marketplace.git";
    rev = "ad73b21dcfbc1926677df80697d2b953dddf3f8c";
    ref = "main";
    narHash = "sha256-ycuUCZ8k83A92hwt8ChPIQTUQnurc4rA0plfAdUOIRE=";
  };

  prunePaths = [
    ".github"
    "benchmarks"
    "docs"
    "plans"
    "research"
    "smoketest"
    "extensions/pi-toast-plugins/tests"
  ];
}
