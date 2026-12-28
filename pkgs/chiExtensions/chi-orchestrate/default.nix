{ buildChiExtension }:

buildChiExtension {
  pname = "chi-orchestrate";
  version = "0.1.0";
  src = ./extension;
  entryPoint = "chi-orchestrate.ex";
}
