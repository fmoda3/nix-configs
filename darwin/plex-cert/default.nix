{ config, lib, pkgs, ... }:
let
  cfg = config.my-darwin.plexCert;
  user = config.system.primaryUser;
  home = config.users.users.${user}.home;
  hmCfg = config.home-manager.users.${user};

  # Paths under the home-manager agenix secretsDir contain
  # "$(getconf DARWIN_USER_TEMP_DIR)", so they must be expanded by a shell.
  # Always interpolate them inside double quotes.
  secretPath = name: hmCfg.age.secrets.${name}.path;

  env = if cfg.staging then "staging" else "production";
  stateDir = "${home}/Library/Application Support/plex-cert";
  # Separate lego state per CA. Otherwise the staging cert would look "not due
  # for renewal" after switching to production, and lego would skip issuance.
  legoPath = "${stateDir}/lego-${env}";
  # Staging certs are untrusted, so keep them away from the path Plex uses.
  p12Path = "${stateDir}/${cfg.domain}${lib.optionalString cfg.staging "-staging"}.p12";
  logPath = "${home}/Library/Logs/plex-cert.log";

  deployHook = pkgs.writeShellApplication {
    name = "plex-cert-deploy";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      cert="''${LEGO_HOOK_CERT_PATH:?}"
      key="''${LEGO_HOOK_CERT_KEY_PATH:?}"
      # Comes from the --env-file secret: lego keeps dotenv vars in its process
      # environment and hooks inherit it.
      : "''${PLEX_P12_PASSWORD:?PLEX_P12_PASSWORD missing from lego env file}"
      out="${p12Path}"
      tmp="$(mktemp "$out.XXXXXX")"
      trap 'rm -f "$tmp"' EXIT

      echo "[plex-cert] Writing PKCS#12 bundle to $out"
      # Plex requires AES-256-CBC + SHA256 MAC; use nixpkgs openssl, not
      # macOS LibreSSL. The password is read from the environment, never argv.
      ${lib.getBin pkgs.openssl}/bin/openssl pkcs12 -export \
        -in "$cert" -inkey "$key" \
        -name "${cfg.domain}" \
        -certpbe AES-256-CBC -keypbe AES-256-CBC -macalg SHA256 \
        -passout env:PLEX_P12_PASSWORD \
        -out "$tmp"
      chmod 600 "$tmp"
      mv -f "$tmp" "$out"
      trap - EXIT

      app="Plex Media Server"
      if [ "$(/usr/bin/osascript -e "application \"$app\" is running")" = "true" ]; then
        echo "[plex-cert] Quitting $app"
        /usr/bin/osascript -e "quit app \"$app\""
        for _ in $(seq 60); do
          [ "$(/usr/bin/osascript -e "application \"$app\" is running")" = "true" ] || break
          sleep 1
        done
        if [ "$(/usr/bin/osascript -e "application \"$app\" is running")" = "true" ]; then
          echo "[plex-cert] $app did not quit within 60s" >&2
          exit 1
        fi
      fi
      echo "[plex-cert] Starting $app"
      /usr/bin/open -a "$app"
    '';
  };

  # lego v5: `run` obtains the cert if missing, otherwise renews only when due
  # (ARI / 1/3 of lifetime remaining) and runs the deploy hook only on issuance.
  renew = pkgs.writeShellApplication {
    name = "plex-cert-renew";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      umask 077
      mkdir -p "${legoPath}"

      # lego only logs (and carries on) when --env-file is missing; fail early.
      envFile="${secretPath "plex_cert_env"}"
      if [ ! -r "$envFile" ]; then
        echo "[plex-cert] env file not readable: $envFile" >&2
        exit 1
      fi

      echo "[plex-cert] $(date -u +%FT%TZ) lego run (${env}) for ${cfg.domain}"
      exec ${lib.getExe pkgs.lego} run \
        --server ${if cfg.staging then "letsencrypt-staging" else "letsencrypt"} \
        --accept-tos \
        --email "${cfg.email}" \
        --domains "${cfg.domain}" \
        --key-type RSA2048 \
        --path "${legoPath}" \
        --dns porkbun \
        --env-file "$envFile" \
        ${lib.concatMapStringsSep " " (r: "--dns.resolvers ${r}") cfg.dnsResolvers} \
        ${lib.optionalString cfg.skipAuthoritativeCheck "--dns.propagation.disable-ans"} \
        --deploy-hook ${lib.getExe deployHook} \
        --deploy-hook-timeout 5m \
        --log.format text
    '';
  };
in
{
  options.my-darwin.plexCert = {
    enable = lib.mkEnableOption "Let's Encrypt cert for Plex Media Server via lego + Porkbun DNS";
    domain = lib.mkOption {
      type = lib.types.str;
      default = "frank.moda";
    };
    email = lib.mkOption {
      type = lib.types.str;
      default = hmCfg.programs.git.settings.user.email;
      defaultText = lib.literalExpression "home-manager git user.email";
      description = "Let's Encrypt account email.";
    };
    staging = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Use the Let's Encrypt staging CA and write to a separate .p12.";
    };
    skipAuthoritativeCheck = lib.mkOption {
      type = lib.types.bool;
      # The VPN intercepts all port-53 traffic. lego queries the authoritative
      # (Porkbun) nameservers with RD=0, which the VPN's recursive resolver
      # won't answer, so that check never passes. The recursive check (above
      # resolvers) still runs, and Let's Encrypt validates independently.
      default = true;
      description = "Pass --dns.propagation.disable-ans to lego.";
    };
    dnsResolvers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # The VPN hijacks all port-53 traffic (UDP, TCP, IPv6), but not 5353.
      # OpenDNS also listens on 5353, so this reaches a real public resolver
      # (verified: debug.opendns.com answers with an OpenDNS server id).
      default = [ "208.67.222.222:5353" "208.67.220.220:5353" ];
      description = "Resolvers lego uses for DNS propagation checks (empty = system).";
    };
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${user}.age.secrets = {
      # dotenv file passed to lego via --env-file (also seen by the hook):
      #   PORKBUN_API_KEY=pk1_...
      #   PORKBUN_SECRET_API_KEY=sk1_...
      #   PLEX_P12_PASSWORD=...
      plex_cert_env.file = ../../secrets/plex_cert_env.age;
    };

    launchd.user.agents.plex-cert = {
      serviceConfig = {
        ProgramArguments = [ (lib.getExe renew) ];
        StartCalendarInterval = [{ Hour = 4; Minute = 15; }];
        StandardOutPath = logPath;
        StandardErrorPath = logPath;
        ProcessType = "Background";
      };
    };
  };
}
