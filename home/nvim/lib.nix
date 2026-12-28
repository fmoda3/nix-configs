# Helper functions for neovim plugin configuration
{
  # Create a plugin with lua configuration from a file
  # Usage: mkLuaPlugin catppuccin-nvim ./config/lua/catppuccin-config.lua
  mkLuaPlugin = plugin: configPath: {
    inherit plugin;
    type = "lua";
    config = builtins.readFile configPath;
  };
}
