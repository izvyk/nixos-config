# The family's Hermes Webapps at one public address, https://<hostname>
# (hermes.nix): each person signs in with Google through Cloudflare Access and
# lands in their own box.
#
#   browser -> Cloudflare Access (Google, policy "Hermes": the family's emails)
#     -> tunnel -> cloudflared: drops any request without a valid Access JWT
#        for this application (originRequest.access)
#     -> nginx on 127.0.0.1: picks the box by the email in that same JWT;
#        an email not in secrets/hermes-web-users.age gets 403 and reaches
#        no box
#     -> the box's Webapp: its own sign-in, OIDC against Cloudflare Access
#        (a SaaS app of its own, see clientIds). The Access session is
#        already there, so the person sees no second prompt.
#
# The box's sign-in is what stands if everything in front of it fails
# (Access app deleted, a bypass policy): without an ID token from the SaaS
# app nobody gets past its login page. Hermes takes whoever it admits for the
# box's owner, so each box has its own SaaS app whose policy admits only its
# owner: a routing mistake then shows someone a login they can't pass, not
# someone else's box. The router reads the email from the JWT cloudflared
# verified, not from Cf-Access-Authenticated-User-Email, a plain header.
#
# Browsers only: the Hermes Desktop and Mobile apps can't sign in through
# Access (upstream says so), and the family doesn't use them.
#
# Cloudflare-side objects (DNS record, Access applications, policy) are made
# by hand; `aud` and `clientIds` below come from them.
#
# Who goes to which box: secrets/hermes-web-users.age, one "<email> <box>"
# per line (this repo is public, the family's emails stay out of it). It is
# read at each request, so a changed file needs no nginx restart.
{ boxes, hostname }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  tunnel = "81f0efdc-2c1f-4e98-a948-a598866e4039";
  port = 9180;
  # Access application "hermes" (self-hosted, <hostname>): its AUD tag.
  aud = "0e5111a6587cbfd41be051ef00c8edd0ad97275399460e287cab8bc03bfcb20e";
  # Per box: the client ID of its own Access application (SaaS, OIDC, public
  # PKCE client, a policy with only the owner's email). Public, not secret.
  clientIds = {
    # App "hermes-webapp", policy "Hermes: hermes-i".
    hermes-i = "0fe0e1a2ea15f9da88a680a66b054521c418aa610a9a0cafcbd73b307372a1ca";
    # App "hermes-webapp-l", policy "Hermes: hermes-l".
    hermes-l = "27752baaa373c3bf882d1771c35d2dfb96938864a5f9eec7098b0f0f042cd54e";
  };

  # The email claim of the Access JWT. Its signature, audience and expiry
  # were checked by cloudflared before the request got here. With the header
  # sent twice, njs joins the values with "," and cloudflared checks the
  # first; [1] is the first one's payload either way.
  # The box for that email, from the users file; "" for anyone else.
  route = pkgs.writeText "hermes-route.js" ''
    import fs from 'fs';
    function email(r) {
      try {
        var payload = r.headersIn['Cf-Access-Jwt-Assertion'].split('.')[1];
        return JSON.parse(Buffer.from(payload, 'base64url').toString()).email.toLowerCase();
      } catch (e) {
        return "";
      }
    }
    function box(r) {
      var e = email(r);
      if (!e) return "";
      try {
        var lines = fs.readFileSync('${config.age.secrets.hermes-web-users.path}', 'utf8').split('\n');
        for (var i = 0; i < lines.length; i++) {
          var f = lines[i].trim().split(/\s+/);
          if (f.length == 2 && f[0].toLowerCase() == e) return f[1];
        }
      } catch (x) {}
      return "";
    }
    export default { box };
  '';
in
{
  # The module's originRequest has no `access`; this adds it to each ingress
  # rule, and the module writes it to cloudflared's config as is.
  options.services.cloudflared.tunnels = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options.ingress = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.either lib.types.str (
              lib.types.submodule {
                options.originRequest.access = lib.mkOption {
                  type = with lib.types; nullOr (attrsOf anything);
                  default = null;
                  description = "Validate the Cloudflare Access JWT (required, teamName, audTag).";
                };
              }
            )
          );
        };
      }
    );
  };

  config = {
    services.cloudflared.tunnels.${tunnel}.ingress.${hostname} = {
      service = "http://127.0.0.1:${toString port}";
      originRequest.access = {
        required = true;
        teamName = "izvyk";
        audTag = [ aud ];
      };
    };

    services.nginx = {
      enable = true;
      additionalModules = [ pkgs.nginxModules.njs ];
      appendHttpConfig = ''
        js_import hermes from ${route};
        js_set $hermes_box_name hermes.box;
        map $hermes_box_name $hermes_box {
          default "";
          ${lib.concatMapStrings (box: ''
            ${box} ${config.containers.${box}.localAddress}:9120;
          '') boxes}
        }
      '';
      virtualHosts.hermes-web = {
        listen = [
          {
            addr = "127.0.0.1";
            inherit port;
          }
        ];
        locations."/" = {
          proxyPass = "http://$hermes_box";
          proxyWebsockets = true;
          extraConfig = ''
            if ($hermes_box = "") {
              return 403;
            }
            proxy_set_header Host $host;
            proxy_set_header X-Forwarded-Proto https;
            # The visitor as Cloudflare saw them. Hermes trusts these headers
            # from the host end of the veth, so none may come from the client.
            proxy_set_header X-Forwarded-For $http_cf_connecting_ip;
            proxy_set_header X-Forwarded-Host "";
            proxy_set_header X-Forwarded-Prefix "";
            proxy_set_header Forwarded "";
            # The box has no use for it.
            proxy_set_header Cf-Access-Jwt-Assertion "";
            # Streamed replies and long-lived sockets.
            proxy_buffering off;
            proxy_read_timeout 1h;
            proxy_send_timeout 1h;
            client_max_body_size 100m;
          '';
        };
      };
    };

    # The Webapp itself comes from publicUrl (hermes.nix, hermes-box.nix).
    # nginx's workers read it (route above).
    age.secrets.hermes-web-users = {
      file = ../../secrets/hermes-web-users.age;
      owner = "nginx";
      mode = "0400";
    };

    containers = lib.genAttrs boxes (box: {
      config.services.hermes-agent.settings.dashboard.oauth = {
        provider = "self-hosted";
        self_hosted = {
          issuer = "https://izvyk.cloudflareaccess.com/cdn-cgi/access/sso/oidc/${clientIds.${box}}";
          client_id = clientIds.${box};
        };
      };
    });
  };
}
