{ lib
, buildGoModule
, makeWrapper
, saml2aws
, awscli2
, fzf
, jq
}:
buildGoModule {
  pname = "oktoast";
  version = "2026-11-19";

  src = fetchGit {
    url = "ssh://git@github.toasttab.com/toasttab/oktoast-setup.git";
    rev = "45a5fe2f8db7cea350202c14a2d2ae7b425fa313";
    ref = "master";
    narHash = "sha256-GjRnKRM59kDH6LUOeyrBg1mIrfBZpWnOio5OPxUozQY=";
  };

  vendorHash = "sha256-uY+inbl3rDcfr8RBfX6XyvXq3UNnRYpqFysr+JsicQY=";

  nativeBuildInputs = [ makeWrapper ];

  postFixup = ''
    wrapProgram $out/bin/oktoast \
      --prefix PATH : ${lib.makeBinPath [
        saml2aws
        awscli2
        fzf
        jq
      ]}
  '';
}
