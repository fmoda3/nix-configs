{ lib
, stdenv
, fetchurl
, makeWrapper
, unzip
}:

let
  # Define binary information for each platform
  version = "271.6135.0";
  sources = {
    "aarch64-darwin" = {
      url = "https://download.jetbrains.com/language-server/kotlin-server/${version}/kotlin-server-${version}-aarch64.sit";
      sha256 = "sha256-EikjAIhtnHlrf6ha6/nSCtSIF3d/XiNsKH8KO7CSy54=";
    };
    "x86_64-darwin" = {
      url = "https://download.jetbrains.com/language-server/kotlin-server/${version}/kotlin-server-${version}.sit";
      sha256 = "sha256-zOeDrA/Flzk8vlC1/JMr5EfOCEFvfhKKuWbVWzv5zF8=";
    };
    "x86_64-linux" = {
      url = "https://download.jetbrains.com/language-server/kotlin-server/${version}/kotlin-server-${version}.tar.gz";
      sha256 = "sha256-4EB7WL2UYi2tbOuHUssUa5cP2qEu5uqNNNNqGx+f0I0=";
    };
    "aarch64-linux" = {
      url = "https://download.jetbrains.com/language-server/kotlin-server/${version}/kotlin-server-${version}-aarch64.tar.gz";
      sha256 = "sha256-J1dT8WnEbFltCcquRIWAd7YlpX4WTd6lJzRBt/14M1M=";
    };
  };

  # Select the appropriate source for the current system
  selectedSource = sources.${stdenv.hostPlatform.system} or (throw "Unsupported system: ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "kotlin-lsp";
  inherit version;

  src = fetchurl {
    inherit (selectedSource) url sha256;
  };

  nativeBuildInputs = [
    makeWrapper
    unzip
  ];

  unpackPhase = ''
    runHook preUnpack

    case "${selectedSource.url}" in
      *.tar.gz) tar -xzf $src ;;
      *) unzip $src ;;
    esac

    runHook postUnpack
  '';

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    
    # Create output directories
    mkdir -p $out/bin $out/share/kotlin-lsp
    
    # Copy all files to share directory
    cp -r kotlin-server-${version}/* $out/share/kotlin-lsp/

    # Make the server executable and bundled Java executable runnable.
    chmod +x $out/share/kotlin-lsp/bin/intellij-server
    ${if stdenv.hostPlatform.isDarwin then ''
      chmod +x $out/share/kotlin-lsp/jbr/Contents/Home/bin/java
    '' else ''
      chmod +x $out/share/kotlin-lsp/jbr/bin/java
    ''}

    # Create wrapper script that points to the standalone server executable.
    makeWrapper $out/share/kotlin-lsp/bin/intellij-server $out/bin/kotlin-lsp
    
    runHook postInstall
  '';

  meta = {
    description = "Kotlin Language Server Protocol implementation";
    homepage = "https://github.com/Kotlin/kotlin-lsp";
    license = lib.licenses.asl20;
    platforms = [
      "aarch64-darwin"
      "x86_64-darwin"
      "aarch64-linux"
      "x86_64-linux"
    ];
    mainProgram = "kotlin-lsp";
  };
}
