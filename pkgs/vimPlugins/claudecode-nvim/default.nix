{ fetchFromGitHub
, vimUtils
, vimPlugins
}:
vimUtils.buildVimPlugin {
  pname = "claudecode-nvim";
  version = "2026-12-11";
  src = fetchFromGitHub {
    owner = "coder";
    repo = "claudecode.nvim";
    rev = "591e2c8577680a40db803d9148cfa1384d0dc40e";
    sha256 = "sha256-4M6KZUOfBJsuktzZvy5qzKlcaxwjmhalwuTixFhaoKM=";
  };
  dependencies = [ vimPlugins.snacks-nvim ];
  meta.homepage = "https://github.com/coder/claudecode.nvim/";
}
