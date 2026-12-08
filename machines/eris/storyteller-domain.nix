_: {
  security.acme = {
    acceptTerms = true;
    defaults.email = "ved@kothavade.com";
    certs."storyteller.kothavade.com" = {
      dnsProvider = "cloudflare";
      credentialFiles.CF_DNS_API_TOKEN_FILE = "/var/lib/storyteller/cloudflare-dns-token";
      group = "caddy";
      reloadServices = [ "caddy.service" ];
    };
  };

  # Let Caddy obtain the existing eris.ts.net certificate from tailscaled.
  systemd.services.tailscaled.environment.TS_PERMIT_CERT_UID = "caddy";

  services.caddy = {
    enable = true;
    openFirewall = false;
    globalConfig = ''
      auto_https disable_redirects
      servers {
        protocols h1 h2
      }
    '';
    virtualHosts."eris.chimaera-scylla.ts.net".extraConfig = ''
      bind 100.109.104.53
      reverse_proxy 127.0.0.1:8001
    '';
    virtualHosts."storyteller.kothavade.com".extraConfig = ''
      bind 100.109.104.53
      tls /var/lib/acme/storyteller.kothavade.com/fullchain.pem /var/lib/acme/storyteller.kothavade.com/key.pem
      reverse_proxy 127.0.0.1:8001
    '';
  };

  systemd.services.caddy = {
    after = [
      "tailscaled.service"
      "acme-storyteller.kothavade.com.service"
    ];
    wants = [ "tailscaled.service" ];
  };
}
