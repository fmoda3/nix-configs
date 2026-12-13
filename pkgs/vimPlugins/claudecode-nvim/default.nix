{ fetchFromGitHub
, vimUtils
, vimPlugins
}:
vimUtils.buildVimPlugin {
  pname = "claudecode-nvim";
  version = "2026-12-12";
  src = fetchFromGitHub {
    owner = "coder";
    repo = "claudecode.nvim";
    rev = "15e37a55c12f98e0f9e8a064192b8db513643457";
    sha256 = "sha256-Xp+lv/Ff8I2Kpluk+W1Rew3/cxVYXUmXZrI0YIlwX0M=";
  };
  dependencies = [ vimPlugins.snacks-nvim ];
  meta.homepage = "https://github.com/coder/claudecode.nvim/";
}
