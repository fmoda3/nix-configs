final: prev:
{
  # Adding packages here, makes them accessible from "pkgs"
  catppuccin = {
    atuin = prev.callPackage ./catppuccin/atuin { };
    bat = prev.callPackage ./catppuccin/bat { };
    btop = prev.callPackage ./catppuccin/btop { };
    delta = prev.callPackage ./catppuccin/delta { };
    eza = prev.callPackage ./catppuccin/eza { };
    fish = prev.callPackage ./catppuccin/fish { };
    ghostty = prev.callPackage ./catppuccin/ghostty { };
    kitty = prev.callPackage ./catppuccin/kitty { };
    yazi = prev.callPackage ./catppuccin/yazi { };
    zsh-syntax-highlighting = prev.callPackage ./catppuccin/zsh-syntax-highlighting { };
    # Plain data, not derivations: fetched at eval time so Nix can read colors.
    fzf = import ./catppuccin/fzf { inherit (prev) lib; };
    palette = import ./catppuccin/palette { inherit (prev) lib; };
    starship = import ./catppuccin/starship { inherit (prev) lib; };
  };
  ccusage = prev.callPackage ./ccusage { };
  chi = prev.callPackage ./chi { };
  buildChiExtension = prev.callPackage ./buildChiExtension { };
  chiExtensions = {
    chi-auto-router = final.callPackage ./chiExtensions/chi-auto-router { };
    chi-orchestrate = final.callPackage ./chiExtensions/chi-orchestrate { };
    chi-rex = final.callPackage ./chiExtensions/chi-rex { };
    chi-status-dashboard = final.callPackage ./chiExtensions/chi-status-dashboard { };
    chi-working-indicator = final.callPackage ./chiExtensions/chi-working-indicator { };
  };
  claude-code = prev.callPackage ./claude-code { };
  codex = prev.callPackage ./codex { };
  freehand = prev.callPackage ./freehand { };
  homebridge = prev.callPackage ./homebridge { };
  homebridge-config-ui-x = prev.callPackage ./homebridge-config-ui-x { };
  kotlin-lsp = prev.callPackage ./kotlin-lsp { };
  mcp-nixos =
    if prev.stdenv.hostPlatform.isDarwin then
      prev.mcp-nixos.override
        {
          python3Packages = prev.python3Packages.overrideScope (_: pythonPrev: {
            anthropic = pythonPrev.anthropic.overridePythonAttrs (old: {
              # The loopback connection times out in the Darwin build sandbox.
              disabledTests = (old.disabledTests or [ ]) ++ [
                "test_aiohttp_refused_connection_is_not_a_timeout"
              ];
            });
            fastmcp = pythonPrev.fastmcp.overridePythonAttrs (old: {
              # MCP 1.30 adds an optional issuer field to serialized client info.
              postPatch = (old.postPatch or "") + ''
                substituteInPlace tests/server/auth/test_oauth_proxy_storage.py \
                  --replace-fail '"cimd_fetched_at": None,' $'"cimd_fetched_at": None,\n                "issuer": None,'
              '';
            });
          });
        }
    else
      prev.mcp-nixos;
  nix-cleanup = prev.callPackage ./nix-cleanup { };
  opencode = prev.callPackage ./opencode { };
  pi-coding-agent = prev.callPackage ./pi-coding-agent { };
  buildPiExtension = prev.callPackage ./buildPiExtension { };
  piExtensions = {
    pi-ask = prev.callPackage ./piExtensions/pi-ask { };
    pi-auto-router = prev.callPackage ./piExtensions/pi-auto-router { };
    pi-claude-bridge = prev.callPackage ./piExtensions/pi-claude-bridge { };
    pi-context = prev.callPackage ./piExtensions/pi-context { };
    pi-notify = prev.callPackage ./piExtensions/pi-notify { };
    pi-orchestrate = prev.callPackage ./piExtensions/pi-orchestrate { };
    pi-processes = prev.callPackage ./piExtensions/pi-processes { };
    pi-rex = prev.callPackage ./piExtensions/pi-rex { };
    pi-working-indicator = prev.callPackage ./piExtensions/pi-working-indicator { };
    pi-status-dashboard = prev.callPackage ./piExtensions/pi-status-dashboard { };
    pi-status-footer = prev.callPackage ./piExtensions/pi-status-footer { };
    pi-subagents = prev.callPackage ./piExtensions/pi-subagents { };
    pi-tasks = prev.callPackage ./piExtensions/pi-tasks { };
    pi-toast = prev.callPackage ./piExtensions/pi-toast { };
    pi-toast-plugins = prev.callPackage ./piExtensions/pi-toast-plugins { };
    pi-teams = prev.callPackage ./piExtensions/pi-teams { };
    pi-web-access = prev.callPackage ./piExtensions/pi-web-access { };
  };
  # python3Packages = prev.python3Packages // {
  #   toast-tools = prev.callPackage ./toast-tools { };
  # };
  toast = {
    oktoast = prev.callPackage ./toast/oktoast { };
    toast-services = prev.callPackage ./toast/toast-services { };
    bedrock-llm-proxy = prev.callPackage ./toast/bedrock-llm-proxy { };
    toast-bedrock-adapter = prev.callPackage ./toast/toast-bedrock-adapter { };
    idp-cli = prev.callPackage ./toast/idp-cli { };
    spelunk = prev.callPackage ./toast/spelunk { };
  };
  vimPlugins = prev.vimPlugins // {
    claudecode-nvim = prev.callPackage ./vimPlugins/claudecode-nvim { };
    lsp-document-highlight-nvim = prev.callPackage ./vimPlugins/lsp-document-highlight-nvim { };
    tiny-code-action-nvim = prev.callPackage ./vimPlugins/tiny-code-action-nvim { };
  };
}
