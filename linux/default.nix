{ config, pkgs, lib, ... }:
let
  cfg = config.my-linux;
in
{

  imports = [
    ./openssh
    ./tailscale
    ./ddclient
    ./hermes
    ./homebridge
    ./home-assistant
  ];

  options.my-linux = {
    enableNixOptimise = lib.mkEnableOption "nix auto optimizations";

    ddclient = lib.mkOption {
      description = "ddclient submodule";
      default = { };
      type = lib.types.submodule {
        options.enable = lib.mkEnableOption "Porkbun dynamic DNS for frank.moda";
      };
    };

    hermes = lib.mkOption {
      description = "hermes submodule";
      default = { };
      type = lib.types.submodule {
        options.enable = lib.mkEnableOption "Hermes Agent";
      };
    };

    homebridge = lib.mkOption {
      description = "homebridge submodule";
      default = { };
      type = lib.types.submodule {
        options.enable = lib.mkEnableOption "Homebridge";
      };
    };

    home-assistant = lib.mkOption {
      description = "home-assistant submodule";
      default = { };
      type = lib.types.submodule {
        options.enable = lib.mkEnableOption "Home Assistant";
      };
    };

    tailscale = lib.mkOption {
      description = "tailscale submodule";
      default = { };
      type = lib.types.submodule {
        options = {
          enable = lib.mkEnableOption "tailscale";
          advertiseExitNode = lib.mkEnableOption "advertise exit node";

          authkey = lib.mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            example = "/run/secrets/tailscale_key";
            description = ''
              A one-time use tailscale key
            '';
          };
        };
      };
    };
  };

  config = {
    nix = {
      package = pkgs.nixVersions.stable;
      settings = {
        auto-optimise-store = cfg.enableNixOptimise;
        # Add cache for nix-community, used mainly for neovim nightly
        substituters = [ "https://nix-community.cachix.org" ];
        trusted-public-keys = [
          "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
        ];
      };
      gc = lib.optionalAttrs cfg.enableNixOptimise {
        automatic = true;
        dates = "weekly";
        options = "--delete-older-than 30d";
      };
      # Enable Flakes
      extraOptions = ''
        experimental-features = nix-command flakes
        ${lib.optionalString cfg.enableNixOptimise ''
          min-free = ${toString (100 * 1024 * 1024)}
          max-free = ${toString (1024 * 1024 * 1024)}
        ''}
      '';
    };

    programs.zsh = {
      enable = true;
      enableCompletion = false;
      promptInit = "";
    };

    users.defaultUserShell = pkgs.zsh;
  };

}
