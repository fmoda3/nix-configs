{ buildChiExtension }:

buildChiExtension {
  pname = "chi-status-dashboard";
  version = "0.1.0";

  src = ./extension;
  entryPoint = "chi-status-dashboard.ex";
}
