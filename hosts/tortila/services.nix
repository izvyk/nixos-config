{
  config,
  tailnet,
  cloudflare-domain,
  ...
}:
let
  svc = name: "https://${name}.${tailnet}";
  # Status dot on each tile: homepage polls the backend directly.
  local = port: "http://127.0.0.1:${toString port}";
in
{
  age.secrets.homepage_env = {
    file = ../../secrets/homepage-env.age;
    mode = "0400";
    owner = "root";
  };

  # Node exits with 143 (128 + SIGTERM) on a normal stop. Without this every
  # stop counts as a failure and sends an alert (monitoring.nix).
  systemd.services.homepage-dashboard.serviceConfig.SuccessExitStatus = [ 143 ];
  # The Next.js server binds process.env.HOSTNAME, 0.0.0.0 by default.
  systemd.services.homepage-dashboard.environment.HOSTNAME = "127.0.0.1";

  services.homepage-dashboard = {
    enable = true;
    listenPort = 2200;
    allowedHosts = "localhost,127.0.0.1,home.${tailnet}";

    # Point this to a secure file outside the nix store (e.g., via sops-nix or agenix)
    environmentFiles = [ config.age.secrets.homepage_env.path ];

    services = [
      {
        "Media & Documents" = [
          {
            "Immich" = {
              description = "Photo & video backup";
              href = svc "immich";
              icon = "sh-immich";
              siteMonitor = local config.services.immich.port;
            };
          }
          {
            "Paperless-ngx" = {
              description = "Documents & OCR";
              href = svc "paperless";
              icon = "sh-paperless-ngx";
              siteMonitor = local config.services.paperless.port;
            };
          }
          {
            "Stirling-PDF" = {
              description = "PDF tools";
              href = svc "stirling";
              icon = "sh-stirling-pdf";
              siteMonitor = local 2211;
            };
          }
          {
            # Public name, not svc:transmute: OIDC (Cloudflare Access)
            # redirects back to APP_URL only.
            "Transmute" = {
              description = "File converter";
              href = "https://convert.${cloudflare-domain}";
              icon = "mdi-file-arrow-left-right";
              siteMonitor = local 3313;
            };
          }
        ];
      }
      {
        "AI & Automation" = [
          {
            "Open WebUI" = {
              description = "AI chat";
              href = svc "open-webui";
              icon = "sh-open-webui";
              siteMonitor = local config.services.open-webui.port;
            };
          }
          {
            "Hermes" = {
              description = "Hermes Agent workspace";
              href = svc "hermes-app";
              icon = "sh-hermes-agent";
              siteMonitor = local 9120;
            };
          }
          {
            "Hermes dashboard" = {
              description = "Hermes Agent dashboard (legacy)";
              href = svc "hermes";
              icon = "sh-hermes-agent";
              siteMonitor = local 9119;
            };
          }
          {
            "T3 Code" = {
              description = "Coding agents (sandboxed container)";
              href = svc "t3code";
              icon = "mdi-code-braces";
              siteMonitor = "http://${config.containers.t3code.localAddress}:3773";
            };
          }
          {
            "n8n" = {
              description = "Workflow automation";
              href = svc "n8n";
              icon = "sh-n8n";
              siteMonitor = local 5678;
            };
          }
        ];
      }
      {
        "Network" = [
          {
            "artemon" = {
              description = "OpenWrt router";
              href = svc "artemon";
              icon = "sh-openwrt";
              siteMonitor = "http://artemon.lan";
            };
          }
        ];
      }
    ];

    widgets = [
      {
        search = {
          provider = "google";
          showSearchSuggestions = true;
          target = "_blank";
        };
      }
      {
        resources = {
          cpu = true;
          cputemp = true;
          memory = true;
          disk = "/";
        };
      }
    ];
  };

  services.immich = {
    enable = true;
    port = 2209;
    host = "127.0.0.1";
    environment.IMMICH_LOG_LEVEL = "warn";
  };
  services.redis.servers.immich.logLevel = "warning";

  services.paperless = {
    enable = true;
    address = "127.0.0.1";
    port = 2208;
    settings = {
      PAPERLESS_CONSUMER_IGNORE_PATTERN = [
        ".DS_STORE/*"
        "desktop.ini"
      ];
      PAPERLESS_OCR_LANGUAGE = "deu+eng+rus";
      PAPERLESS_OCR_USER_ARGS = {
        optimize = 1;
        pdfa_image_compression = "lossless";
      };
      PAPERLESS_URL = svc "paperless";
      PAPERLESS_CORS_ALLOWED_HOSTS = svc "paperless";
    };
  };

  # Sync server for shell history and agent threads (Atuin Threads). Clients
  # encrypt end to end: this server only ever stores ciphertext records.
  # Tailnet-only via svc:atuin (network.nix).
  services.atuin = {
    enable = true;
    host = "127.0.0.1";
    port = 2215;
    # Closed: the one account exists. Otherwise any tailnet peer that may
    # reach svc:atuin could create accounts and fill the disk. Briefly set to
    # true to add another account.
    openRegistration = false;
  };

  # Root-owned: n8n runs with DynamicUser (there is no n8n user) and gets the
  # token as a systemd credential, which PID 1 reads as root.
  age.secrets."n8n-runners-auth-token" = {
    file = ../../secrets/n8n-runners-auth-token.age;
    mode = "0400";
  };

  services.n8n = {
    enable = true;
    environment = {
      # Backend is plaintext HTTP on loopback; TLS is terminated by
      # tailscaled (tailnet) and cloudflared (public webhooks) in front.
      # Secure cookies require the browser-facing HTTPS scheme.
      N8N_SECURE_COOKIE = "true";
      N8N_LISTEN_ADDRESS = "127.0.0.1";
      N8N_PORT = "5678";
      N8N_PROTOCOL = "http";
      WEBHOOK_URL = "https://n8n.${cloudflare-domain}/";
      N8N_EDITOR_BASE_URL = svc "n8n";
      N8N_RUNNERS_ENABLED = "true";
      N8N_RUNNERS_AUTH_TOKEN_FILE = config.age.secrets."n8n-runners-auth-token".path;
    };

    # Built-in task runner support (nixos-26.05)
    taskRunners = {
      enable = true;
      environment = {
        # Optional overrides — defaults derived from broker settings automatically
        # N8N_RUNNERS_TASK_TIMEOUT = "300";
        N8N_RUNNERS_MAX_CONCURRENCY = "10";
      };
    };
  };
  # The launcher's health check listens on *:5680 and has a port setting but
  # no address one. Loopback-only at the unit level instead: it and the
  # runners only talk to n8n's broker on 127.0.0.1 (Code nodes get no network
  # modules by default).
  systemd.services.n8n-task-runner.serviceConfig = {
    IPAddressDeny = "any";
    IPAddressAllow = "localhost";
  };

  services.stirling-pdf = {
    enable = true;
    environment = {
      SERVER_PORT = 2211;
      # Spring Boot binds all interfaces by default.
      SERVER_ADDRESS = "127.0.0.1";
    };
  };

  age.secrets.open-webui-env = {
    file = ../../secrets/open-webui-env.age;
    owner = "root";
    mode = "0400";
  };

  services.open-webui = {
    enable = true;
    port = 2213;
    environmentFile = config.age.secrets.open-webui-env.path;
    environment = {
      # Native email/password login, tailnet-only. No Cloudflare exposure:
      # the public front door for family is the Hermes Telegram bot.
      WEBUI_URL = svc "open-webui";
      WEBUI_AUTH = "True";
      ENABLE_LOGIN_FORM = "True";
      # WEBUI_SECRET_KEY (mandatory with auth on) comes from environmentFile
      # so it never lands in the world-readable Nix store. The secret file
      # holds a single line: WEBUI_SECRET_KEY=<long random hex>.
      ANONYMIZED_TELEMETRY = "False";
      DO_NOT_TRACK = "True";
      SCARF_NO_ANALYTICS = "True";
    };
  };

  # Fix double-CoW: use btrfs driver instead of overlay2
  virtualisation.docker = {
    enable = true;
    daemon.settings = {
      "storage-driver" = "btrfs";
    };
  };

  # Persistent data directories, created before containers start
  systemd.tmpfiles.rules = [
    "d /var/lib/transmute 0750 root root -"
  ];

  age.secrets.cloudflared-convert-oidc = {
    file = ../../secrets/cloudflared-convert-oidc.age;
    owner = "root";
    mode = "0400";
  };

  virtualisation.oci-containers = {
    backend = "docker";
    containers = {
      transmute = {
        # Pinned: with :latest docker pulls once and never again (pull =
        # "missing"), which left June's image running. Bump by hand from
        # https://github.com/transmute-app/transmute/releases
        image = "ghcr.io/transmute-app/transmute:v2.2.1";
        autoStart = true;
        # The app runs as PID 1 and has no SIGTERM handler, so the kernel
        # drops the signal: every stop waited 10 s for docker's SIGKILL and
        # ended as a failure (137), i.e. an alert on each deploy. docker's
        # init forwards the signal.
        extraOptions = [ "--init" ];
        ports = [ "127.0.0.1:3313:3313" ];
        volumes = [
          "/var/lib/transmute:/app/data"
        ];
        environmentFiles = [
          config.age.secrets.cloudflared-convert-oidc.path # contains OIDC_CLIENT_SECRET
        ];
        environment = {
          # App URL — must match what Cloudflare redirects to
          APP_URL = "https://convert.${cloudflare-domain}";

          # OIDC config
          OIDC_DISPLAY_NAME = "Google";
          OIDC_CLIENT_ID = "3c10529ab81a022a4fa7ac1a5dab479a38be2a51fca8ab7d41e250a0cb9f0944";
          OIDC_ISSUER_URL = "https://izvyk.cloudflareaccess.com/cdn-cgi/access/sso/oidc/3c10529ab81a022a4fa7ac1a5dab479a38be2a51fca8ab7d41e250a0cb9f0944";
          OIDC_AUTO_CREATE_USERS = "true";
          OIDC_AUTO_LAUNCH = "true";

          # Disable local password auth - OIDC only
          ALLOW_REGISTRATION = "false";
        };
      };

      hermes = {
        # Pinned to a stable release; upstream publishes moving `:stable`
        # too, but an explicit version keeps deploys reproducible.
        image = "nousresearch/hermes-agent:v1.0.7";
        cmd = [
          "gateway"
          "run"
        ];
        ports = [
          "127.0.0.1:9119:9119" # web dashboard (deprecated upstream)
          "127.0.0.1:8642:8642" # gateway API (the dashboard talks to this)
          # Gateway Webapp, which Hermes Mobile connects to. Its settings and
          # password sign-in live in the mutable /var/lib/hermes/config.yaml
          # (webapp.*, dashboard.basic_auth, dashboard.trusted_proxies with the
          # docker bridge gateway), set once by hand after the first deploy.
          "127.0.0.1:9120:9120"
        ];
        volumes = [ "/var/lib/hermes:/opt/data" ];
        environment = {
          # HERMES_HOME in the image is /opt/data, seeded from the volume.
          HERMES_DASHBOARD = "1";
        };
        environmentFiles = [ config.age.secrets.hermes-env.path ];
      };
    };
  };

  age.secrets.hermes-env = {
    file = ../../secrets/hermes-env.age;
  };
}
