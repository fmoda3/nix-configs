{ config, pkgs, lib, ... }:
let
  cfg = config.my-home;
in
{

  imports = [
    ./aws
    ./atuin
    ./bat
    ./btop
    ./chi
    ./claude-code
    ./codex
    ./delta
    ./direnv
    ./eza
    ./fish
    ./freehand
    ./fzf
    ./games
    ./gh
    ./ghostty
    ./git
    ./jq
    # ./kitty
    ./lazygit
    ./navi
    ./nh
    ./nix-your-shell
    ./nvim
    ./opencode
    ./pi
    ./rex
    ./secrets
    ./starship
    ./tmux
    ./yazi
    ./zoxide
    ./zsh
  ];

  options.my-home = {
    includeFonts = lib.mkEnableOption "fonts";
    useNeovim = lib.mkEnableOption "neovim";
    isWork = lib.mkEnableOption "work profile";
    includeGames = lib.mkEnableOption "games";
    includeAI = lib.mkEnableOption "AI";
    flake = lib.mkOption {
      description = "Flake string to use for nh";
      default = "";
      type = lib.types.str;
    };
  };

  config = {
    # Home Manager needs a bit of information about you and the
    # paths it should manage.
    home = {
      packages = with pkgs; let
        commonPackages = [
          # command line utilities
          ack
          ccusage
          comma
          curl
          duf
          dust
          fastfetch
          fd
          htop
          gping
          nh
          nix-cleanup
          nodejs
          playwright-mcp
          procs
          ripgrep
          sd
          tldr
          tokei
          typst
          wget
          xh
        ];
        fontPackages = [
          # Fonts
          cozette
          nerd-fonts.fira-code
          nerd-fonts.fira-mono
          nerd-fonts.inconsolata
          nerd-fonts.iosevka
          nerd-fonts.iosevka-term
          nerd-fonts.iosevka-term-slab
          nerd-fonts.monaspace
          nerd-fonts.terminess-ttf
          monocraft
          scientifica
        ];
        vimPackage = [ vim ];
        workPackages = [
          # Work packages
          acli
          android-tools
          autossh
          colima
          docker
          docker-compose
          docker-credential-helpers
          gws
          heroku
          postgresql
          src-cli
          toast.bedrock-llm-proxy
          toast.idp-cli
          toast.oktoast
          toast.toast-bedrock-adapter
          toast.toast-services
          toast.spelunk
        ];
      in
      commonPackages
      ++ (lib.optionals cfg.includeFonts fontPackages)
      ++ (lib.optionals (!cfg.useNeovim) vimPackage)
      ++ (lib.optionals cfg.isWork workPackages);
    };

    fonts.fontconfig.enable = cfg.includeFonts;

    programs.nix-index.enable = true;
  };

}
