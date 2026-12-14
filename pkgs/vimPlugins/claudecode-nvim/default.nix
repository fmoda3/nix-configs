{ fetchFromGitHub
, vimUtils
, vimPlugins
}:
vimUtils.buildVimPlugin {
  pname = "claudecode-nvim";
  version = "2026-12-14";
  src = fetchFromGitHub {
    owner = "coder";
    repo = "claudecode.nvim";
    rev = "d9ab81b9e21e15f26c6f31bb6b9dae37757a0efe";
    sha256 = "sha256-7DDF4bmzf3Y57GMiU4eSG8K4Gj9Tgnpks26zwBkxZjU=";
  };
  dependencies = [ vimPlugins.snacks-nvim ];
  meta.homepage = "https://github.com/coder/claudecode.nvim/";
}
