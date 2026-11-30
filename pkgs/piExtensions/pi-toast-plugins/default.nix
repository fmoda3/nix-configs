{ buildPiExtension }:

# The Toast Claude Code plugin marketplace, which ships a pi bridge extension
# (extensions/pi-toast-plugins) declared through package.json's `pi.extensions`,
# so pi loads it from the repository root and the bridge finds plugins/ beside it.
buildPiExtension {
  pname = "pi-toast-plugins";
  version = "2026-11-30";

  src = fetchGit {
    url = "ssh://git@github.toasttab.com/toasttab/claude-marketplace.git";
    rev = "6b181a209f99221a27cfaaa40043c64700fed8b5";
    ref = "main";
    narHash = "sha256-E3Xq2hnb5FlahIotyHeYaHgXBW4nglQsq0JkAnPjss0=";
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
