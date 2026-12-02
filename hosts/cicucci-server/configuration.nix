{
  imports = [
    ../../darwin
  ];

  my-darwin = {
    isServer = true;
    enableNixOptimise = true;
    plexCert = {
      enable = true;
      # Verified against Let's Encrypt staging 2026-12-02. Set true to re-test.
      staging = false;
    };
  };

  # Used for backwards compatibility, please read the changelog before changing.
  # $ darwin-rebuild changelog
  system.stateVersion = 6;
}
