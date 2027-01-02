{ lib
, stdenv
, fetchFromGitHub
, nix-update-script
, python3Packages
, versionCheckHook
,
}:
let
  # Freehand requires anthropic>=1.13,<2 (SDK 2.x changes API-key auth);
  # nixpkgs ships 2.x, so pin the last 1.x release.
  anthropic = python3Packages.anthropic.overridePythonAttrs (prev: rec {
    version = "1.17.0";
    src = fetchFromGitHub {
      owner = "anthropics";
      repo = "anthropic-sdk-python";
      tag = "v${version}";
      hash = "sha256-A4MOxZKCsc9LFiVDH1pL6ejDchOopJ4jHQiZQAwfbVU=";
    };
    disabledTests = (prev.disabledTests or [ ]) ++ lib.optionals stdenv.hostPlatform.isDarwin [
      # error while attempting to bind on address ('127.0.0.1', 0): [errno 1] operation not permitted
      "test_async_dropped_stream"
    ];
  });
in
python3Packages.buildPythonApplication (finalAttrs: {
  pname = "freehand-ai";
  version = "0.2.2";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "microsoft";
    repo = "FreeHand";
    tag = "v${finalAttrs.version}";
    hash = "sha256-2K3lixUyYd912xXspzf8odKyj858g88Ye++oxy+YmwY=";
  };

  build-system = with python3Packages; [ setuptools ];

  dependencies = [
    anthropic
  ] ++ (with python3Packages; [
    pillow
    prompt-toolkit
    rich
  ]);

  pythonImportsCheck = [ "freehand" ];

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  passthru.updateScript = nix-update-script { };

  meta = {
    description = "Agent harness that leaves the decisions to the model";
    homepage = "https://microsoft.github.io/FreeHand/";
    changelog = "https://github.com/microsoft/FreeHand/blob/${finalAttrs.src.tag}/CHANGELOG.md";
    license = lib.licenses.mit;
    mainProgram = "freehand";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
})
