{ buildPiExtension }:

# The Toast Claude Code plugin marketplace, which ships a pi bridge extension
# (extensions/pi-toast-plugins) declared through package.json's `pi.extensions`,
# so pi loads it from the repository root and the bridge finds plugins/ beside it.
buildPiExtension {
  pname = "pi-toast-plugins";
  version = "2026-12-11";

  src = fetchGit {
    url = "ssh://git@github.toasttab.com/toasttab/claude-marketplace.git";
    rev = "ac7055a0a07f54fc499e82cf0fe48293019e5a56";
    ref = "main";
    narHash = "sha256-u3kR3ZfbgfHsbAVnUJek/Y4/O0jaieiDxETK9dAvDpo=";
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
