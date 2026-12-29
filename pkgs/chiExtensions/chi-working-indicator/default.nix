{ buildChiExtension }:

buildChiExtension {
  pname = "chi-working-indicator";
  version = "1.0.0";

  src = ./extension;
  entryPoint = "chi-working-indicator.tui.ex";
}
