{
  config,
  lib,
  pkgs,
  ...
}:
let
  tailnet = "shorthair-inconnu.ts.net";
  cloudflare-domain = "netak.li";
  # Tailscale Services hosted on this machine (bare names; the serve unit
  # below adds the `svc:` prefix): the ones it advertises.
  serveNames = [
    "home"
    "immich"
    "paperless"
    "n8n"
    "stirling"
    "open-webui"
    "transmute"
    "hermes-api"
    "hermes-app"
    "artemon"
    "t3code"
    "herdr"
    "minilab"
    "atuin"
  ];
in
{
  _module.args = {
    tailnet = tailnet;
    cloudflare-domain = cloudflare-domain;
  };
  networking.hostName = "tortila";

  ### NICs

  # Wired only. No WiFi: no radio for anyone in range to talk to, and no
  # LAN password on a box that runs untrusted agents. For maintenance away
  # from the cable, USB tethering from a phone (or a USB Ethernet adapter)
  # shows up as an en* link and is picked up by the network below.
  networking.useDHCP = false;

  systemd.network = {
    enable = true;

    # Online as soon as one link is routable: at the table eno1 has no
    # carrier and only the tethered phone is up.
    wait-online.anyInterface = true;

    # NixOS containers (privateNetwork) set up the host side of their ve-*
    # link themselves (hostAddress, route to localAddress). Left managed,
    # systemd's built-in 80-container-ve.network claims the link: it adds
    # its own DHCP-server range and, whenever networkd restarts (any deploy
    # that changes network config), removes the container's address and
    # route, cutting herdr/t3code off until they are restarted.
    networks."05-nixos-containers" = {
      matchConfig.Name = "ve-*";
      linkConfig.Unmanaged = true;
    };

    networks."10-ethernet" = {
      # eno1, plus USB tethering / USB Ethernet adapters (enp0s20f0u…, enx…)
      matchConfig.Name = "en*";

      networkConfig = {
        DHCP = "yes";
        IPv6PrivacyExtensions = "kernel";
      };

      linkConfig.RequiredForOnline = "routable";
    };
  };

  ### SSH

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      # Deploys run on the box (upd), and root has no authorized keys.
      PermitRootLogin = "no";
      KbdInteractiveAuthentication = false;
      Macs = [
        "hmac-sha2-512-etm@openssh.com"
        "hmac-sha2-256-etm@openssh.com"
        "umac-128-etm@openssh.com"
        # Needed by Solid Explorer's SFTP client (no ETM support there).
        # MACs can't be scoped in a Match block, so this applies to all
        # connections — accepted tradeoff: sshd is only reachable from the
        # tailnet (firewall opens 22 on tailscale0 only) plus physical console.
        "hmac-sha2-512"
      ];
    };
    # backupreader = phone (Solid Explorer) browsing the btrbk snapshots.
    # Chroot straight into the /backup automount: chroot() is a path lookup,
    # so it triggers the automount, and the open session keeps /backup busy
    # (no idle unmount mid-browse). The old bind mounts of
    # /backup/{laptop,masterdata} were stopped together with backup.mount on
    # idle unmount and nothing brought them back -> empty folders.
    # Dropped bind options, per option:
    #   ro: writes are already blocked by `-R`, by the btrbk-owned 0755
    #       target dirs, and by the snapshots being read-only subvolumes.
    #   noexec/nosuid/nodev: irrelevant, this user only gets internal-sftp.
    # /backup holds only laptop/ and masterdata/, so the view is unchanged.
    extraConfig = ''
      Match User backupreader
        ChrootDirectory /backup
        ForceCommand internal-sftp -R
        DisableForwarding yes
        PermitTunnel no
        PermitTTY no
    '';
  };

  systemd.services.sshd = {
    serviceConfig = {
      OOMScoreAdjust = -900; # Kernel OOM killer avoids it (-1000 = never kill)
      Nice = -5; # Higher CPU scheduling priority
    };
  };

  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

  age.identityPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

  networking.nftables.enable = true;
  networking.firewall = {
    enable = true;
    # tailscale0 is deliberately NOT trusted: every tailnet peer (including
    # compromised devices) gets only the ports listed below, not the whole host.
    trustedInterfaces = [ ];
    # Allow the Tailscale UDP port through the firewall
    allowedUDPPorts = [ config.services.tailscale.port ];
    # Strict RPF: a packet is dropped unless the route back to its source
    # leaves through the interface it came in on, so nobody on the LAN can
    # inject packets claiming a tailnet or container source address. Loose
    # was only needed for the old wired + WiFi setup (two links on one
    # subnet). The exit node doesn't need loose: peers' packets arrive on
    # tailscale0 and route back via tailscale0 (table 52); internet replies
    # return on the uplink they left from. The tailscale module forces loose
    # only for useRoutingFeatures client/both, i.e. devices USING an exit
    # node.
    checkReversePath = true;
    interfaces."tailscale0" = {
      # Only SSH: every app is served via Tailscale Services (svc:*).
      # tailscaled receives the WireGuard traffic itself, terminates TLS
      # and proxies plaintext to localhost — nothing else needs a
      # firewall port, and per-app ports are gone entirely.
      allowedTCPPorts = [
        22 # SSH — removing this locks you out over the tailnet
      ];
    };
  };

  ### INGRESS

  services.tailscale = {
    enable = true;
    # Unstable daemon: Services cert issuance (TLS on svc: names) is under
    # active development; stable 1.98 fails ACME orders for service names.
    # The serve *module* is identical in both channels, only the daemon matters.
    package = pkgs.unstable.tailscale;
    extraSetFlags = [ "--advertise-exit-node" ];
    # Exit node: turns on IP forwarding. Unlike client/both it leaves
    # reverse-path filtering strict.
    useRoutingFeatures = "server";
    extraUpFlags = [ ];
  };

  # No LLMNR (Windows-style name lookup by multicast on the LAN): it answers
  # and asks "who is <name>?" on 5355, which nobody here needs; names
  # resolve via MagicDNS and the router.
  services.resolved.settings.Resolve.LLMNR = false;
  # 2. Force tailscaled to use nftables (Critical for clean nftables-only systems)
  # This avoids the "iptables-compat" translation layer issues.
  systemd.services.tailscaled.serviceConfig.Environment = [
    "TS_DEBUG_FIREWALL_MODE=nftables"
  ];

  systemd.services.tailscaled = {
    serviceConfig = {
      OOMScoreAdjust = -900;
      Nice = -5;
    };
  };

  # Every app gets its own MagicDNS name (<service>.<tailnet>) on 443 with
  # a Tailscale-provisioned cert; tailscaled terminates TLS and proxies
  # plaintext HTTP to the local backends. Prefer one entry per service —
  # sharing a single svc: name would lose the unique names and is only
  # useful for HA/failover across hosts, which we don't have.
  #
  # Served purely via CLI-wrapping units below: the NixOS
  # `services.tailscale.serve.services` schema (and raw config files) cannot
  # express the needed combo — `--https=443` TLS termination up front with a
  # plaintext `http://…` backend. The config-file equivalent
  # ("tcp:443" = "https://…") would ALSO require TLS on the backend,
  # which our apps don't speak, and plain "http://…" values are raw L4
  # TCP forwards with no TLS at all.
  # NOTE: the Anki container stays localhost-only on purpose — it is a
  # backend for n8n automation, not something to open even to the tailnet.
  systemd.services.tailscale-serve-l7 =
    let
      tailscale = lib.getExe config.services.tailscale.package;
      https = svc: target: "${tailscale} serve --service=${svc} --https=443 ${target}";
      tcp =
        svc: port: target:
        "${tailscale} serve --service=${svc} --tcp=${toString port} ${target}";
      # NOTE: the SSH endpoint stays a raw L4 forward — no TLS involved.
      endpoints = lib.concatLines [
        (https "svc:home" "http://127.0.0.1:${toString config.services.homepage-dashboard.listenPort}")
        (https "svc:immich" "http://127.0.0.1:${toString config.services.immich.port}")
        (https "svc:paperless" "http://127.0.0.1:${toString config.services.paperless.port}")
        (https "svc:n8n" "http://127.0.0.1:5678")
        (https "svc:stirling" "http://127.0.0.1:2211")
        (https "svc:open-webui" "http://127.0.0.1:${toString config.services.open-webui.port}")
        (https "svc:atuin" "http://127.0.0.1:${toString config.services.atuin.port}")
        (https "svc:transmute" "http://127.0.0.1:3313")
        (https "svc:hermes-api" "http://127.0.0.1:8642")
        # Philipp's Hermes box (hermes.nix): Webapp and Hermes Mobile
        # (https://hermes-app.<tailnet>, no port).
        (https "svc:hermes-app" "http://${config.containers.hermes-phil.localAddress}:9120")
        # Not loopback: T3 Code lives in its own container (t3code.nix).
        (https "svc:t3code" "http://${config.containers.t3code.localAddress}:3773")
        # SSH into the herdr container (herdr.nix): herdr-core has no port of
        # its own, clients run `hc connect` over SSH.
        (tcp "svc:herdr" 22 "tcp://${config.containers.herdr.localAddress}:22")
        (https "svc:artemon" "http://artemon.lan:80")
        (tcp "svc:artemon" 22 "tcp://artemon.lan:22")
        # SSH into the mini-lab VM (minilab.nix): its own keys, no account on
        # this host needed. Refused while the VM is off.
        (tcp "svc:minilab" 22 "tcp://minilab:22")
      ];
    in
    {
      description = "Create L7 HTTPS endpoints for Tailscale Services";
      after = [ "tailscaled.service" ];
      wants = [ "tailscaled.service" ];
      bindsTo = [ "tailscaled.service" ];
      partOf = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      # Idempotent: re-running the same serve command is a no-op, and NixOS
      # restarts the unit whenever `script` changes (i.e. on every edit here).
      # Restarts together with tailscaled so a daemon restart (or late login)
      # re-applies the config instead of silently staying down.
      #
      # `tailscale serve --service=…` configures AND advertises in one go, but
      # a later `serve reset` (or any state loss) silently drops
      # advertisements — services show "0 hosts" with no trace in the Nix
      # config — so advertise everything again at the end. This used to be a
      # second unit, which lost the race against a tailscaled restart during
      # a switch ("Dependency failed") and then never ran again.
      # NOTE: advertising is not approval — a fresh host or service still
      # needs one-time Approve in the admin console (or autoApprovers in the
      # tailnet policy).
      #
      # `tailscale wait` first: when a switch restarts tailscaled (package
      # update), partOf restarts this unit in the same second and `serve`
      # fails with "unexpected state: NoState". The retry below heals it, but
      # switch-to-configuration has already reported the unit as failed.
      script =
        ''
          ${tailscale} wait --timeout=2m
        ''
        + endpoints
        + lib.concatMapStrings (name: ''
          ${tailscale} serve advertise svc:${name}
        '') serveNames;
      # tailscaled may still be logging in when this first runs: retry with
      # backoff (5 s up to 2 min), and give up after 10 starts in 15 min so a
      # persistent error ends up in `systemctl --failed` instead of looping.
      startLimitBurst = 10;
      startLimitIntervalSec = 15 * 60;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 5;
        RestartSteps = 5;
        RestartMaxDelaySec = "2min";
      };
    };

  age.secrets.cloudflared-tortila-tunnel = {
    file = ../../secrets/cloudflared-tortila-tunnel.age;
    owner = "root";
    mode = "0400";
  };

  services.cloudflared = {
    enable = true;
    # Unstable tracks cloudflared releases faster than stable (stable is
    # stuck on 2026.5.2). The eMudhra mitigation lives in Go's crypto/x509
    # (unstable already builds with go1.27.3), not in cloudflared itself.
    package = pkgs.unstable.cloudflared;
    tunnels."81f0efdc-2c1f-4e98-a948-a598866e4039" = {
      credentialsFile = config.age.secrets.cloudflared-tortila-tunnel.path;
      ingress = {
        "pdf.${cloudflare-domain}" = "http://127.0.0.1:2211";
        "convert.${cloudflare-domain}" = "http://127.0.0.1:3313";

        # n8n: наружу открываются исключительно production-вебхуки.
        # cloudflared трактует path как регулярное выражение (Go regexp),
        # которое ищется в любом месте пути, поэтому оно привязано к началу
        # через `^`: без него "/webhook/*" совпадало бы и с /webhook-test/…,
        # и с /foo/webhook, и с голым /webhook (оболочка редактора). Тестовые
        # триггеры (/webhook-test/…) намеренно исключены: они выполняют
        # workflow в test-режиме и возвращают вывод в HTTP-ответе, что
        # может утекать секреты. Для отладки используйте tailnet-имя
        # (https://n8n.<tailnet>/webhook-test/…) — редактор доступен там
        # и, за Cloudflare Access, на n8n.${cloudflare-domain} (ниже).
        # Остальное на этом хосте падает в `default = http_status:404` ниже.
        "hooks.${cloudflare-domain}" = {
          service = "http://127.0.0.1:5678";
          path = "^/webhook/";
        };

        # The n8n editor for a friend: Google sign-in at Cloudflare Access
        # (application "n8n", policy "n8n editor": the admitted emails, kept
        # there because this repo is public), then their own n8n account.
        # cloudflared drops any request without a valid JWT for that
        # application (`access` option: hermes-web.nix). A hostname of its
        # own, because hooks.${cloudflare-domain} takes webhooks from anyone.
        # NOTE: whoever can edit workflows can send requests from this host:
        # to its loopback services (AnkiConnect has no key), the LAN and the
        # tailnet. Admit only people trusted with that.
        "n8n.${cloudflare-domain}" = {
          service = "http://127.0.0.1:5678";
          originRequest.access = {
            required = true;
            teamName = "izvyk";
            audTag = [ "879f9a0dca24c526832d43cf0bbb0951f852a091baaaf72ab8c0213dce9048d9" ];
          };
        };
      };
      default = "http_status:404";
    };
  };
}
