{ buildChiExtension }:

buildChiExtension {
  pname = "chi-orchestrate";
  version = "1.0.0";
  src = ./extension;
  entryPoint = "chi-orchestrate.ex";
}
