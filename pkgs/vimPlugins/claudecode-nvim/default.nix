{ fetchFromGitHub
, vimUtils
, vimPlugins
}:
vimUtils.buildVimPlugin {
  pname = "claudecode-nvim";
  version = "2026-12-03";
  src = fetchFromGitHub {
    owner = "coder";
    repo = "claudecode.nvim";
    rev = "b9a7edf6056c0e8995c75634f588413b3b83ac01";
    sha256 = "sha256-rfcXMSueS6w+Y9nl0KMyqt2Lvqt0A3CN9Vg4N1iGAtE=";
  };
  dependencies = [ vimPlugins.snacks-nvim ];
  meta.homepage = "https://github.com/coder/claudecode.nvim/";
}
