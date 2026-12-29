{ buildChiExtension }:

buildChiExtension {
  pname = "chi-status-dashboard";
  version = "1.0.0";

  src = ./extension;
  entryPoint = "chi-status-dashboard.ex";
}
