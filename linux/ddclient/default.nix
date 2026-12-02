{ config, lib, pkgs, ... }:
let
  rootDomain = "frank.moda";

  # Discovers our public IPv4 via Porkbun's authenticated /ping endpoint.
  # ddclient runs as a DynamicUser, so the agenix secret is handed in via
  # systemd LoadCredential. Keys go over stdin, never argv.
  porkbunIpv4 = pkgs.writeShellApplication {
    name = "porkbun-ipv4";
    runtimeInputs = [ pkgs.curl pkgs.jq pkgs.gnused pkgs.coreutils ];
    text = ''
      creds="''${CREDENTIALS_DIRECTORY:?}/porkbun"
      apikey=$(sed -n 's/^apikey=//p' "$creds" | tr -d '[:space:]')
      secretapikey=$(sed -n 's/^secretapikey=//p' "$creds" | tr -d '[:space:]')

      jq -n --arg a "$apikey" --arg s "$secretapikey" '{apikey: $a, secretapikey: $s}' \
        | curl -4 --fail --silent --show-error --max-time 30 \
            -H 'Content-Type: application/json' --data @- \
            https://api.porkbun.com/api/json/v3/ping \
        | jq -er 'select(.status == "SUCCESS") | .yourIp'
    '';
  };
in
{
  config = lib.mkIf config.my-linux.ddclient.enable {
    # Contents (ddclient config syntax, read by both ddclient and porkbun-ipv4):
    #   apikey=pk1_...
    #   secretapikey=sk1_...
    age.secrets.porkbun_ddns.file = ../../secrets/porkbun_ddns.age;

    services.ddclient = {
      enable = true;
      interval = "15min";
      protocol = "porkbun";
      secretsFile = config.age.secrets.porkbun_ddns.path;
      usev4 = "cmdv4, cmdv4=${lib.getExe porkbunIpv4}";
      usev6 = "disabled";
      # ddclient reads each record via dns/retrieveByNameType and only calls
      # dns/editByNameType when its content differs. Changes are logged to the
      # journal as "SUCCESS: <host>: IPv4 address set to <ip>".
      extraConfig = ''
        root-domain=${rootDomain}
      '';
      domains = [ rootDomain "www.${rootDomain}" ];
    };

    systemd.services.ddclient.serviceConfig.LoadCredential = [
      "porkbun:${config.age.secrets.porkbun_ddns.path}"
    ];
  };
}
