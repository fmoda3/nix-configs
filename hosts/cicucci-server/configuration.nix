{
  imports = [
    ../../darwin
  ];

  my-darwin = {
    isServer = true;
    enableNixOptimise = true;
    plexCert = {
      enable = true;
      # First run against Let's Encrypt staging; flip to false once verified.
      staging = true;
    };
  };

  # Used for backwards compatibility, please read the changelog before changing.
  # $ darwin-rebuild changelog
  system.stateVersion = 6;
}
