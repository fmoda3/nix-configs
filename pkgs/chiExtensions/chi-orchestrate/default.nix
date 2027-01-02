{ buildChiExtension }:

buildChiExtension {
  pname = "chi-orchestrate";
  version = "1.2.0";
  src = ./extension;
  entryPoint = "chi-orchestrate.ex";
}
