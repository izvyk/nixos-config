let
  # Laptop host key (cat /etc/ssh/ssh_host_ed25519_key.pub)
  laptopRoot = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILzdcY0w+18146cN/pBejk+2H5MifrHFvDbNyYPXIgIf root@NixPC";
  # Server host key
  serverRoot = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDPI3xUUvndkvdm2DiHKAl+7pu6D9k3WsrPwLyfBHpTe root@nixos";
in
{
  # Laptop secrets
  "syncthing-cert.age".publicKeys = [ laptopRoot ];
  "syncthing-key.age".publicKeys = [ laptopRoot ];
  "btrbk-ssh-key.age".publicKeys = [ laptopRoot ];

  # Server secrets
  "user-dev-password.age".publicKeys = [ serverRoot ];
  "homepage-env.age".publicKeys = [ serverRoot ];
  "cloudflared-tortila-tunnel.age".publicKeys = [ serverRoot ];
  "cloudflared-convert-oidc.age".publicKeys = [ serverRoot ];
  "n8n-runners-auth-token.age".publicKeys = [ serverRoot ];
  "open-webui-env.age".publicKeys = [ serverRoot ];
  "hermes-env.age".publicKeys = [ serverRoot ];
  "backup-luks.age".publicKeys = [ serverRoot ];
  "casting-filter-env.age".publicKeys = [ serverRoot ];
  "tortila-alerts-env.age".publicKeys = [ serverRoot ];
  # Hermes boxes (hosts/tortila/hermes-box.nix): one env file each.
  "hermes-phil-env.age".publicKeys = [ serverRoot ];
  "hermes-i-env.age".publicKeys = [ serverRoot ];
  "hermes-a-env.age".publicKeys = [ serverRoot ];
  "hermes-l-env.age".publicKeys = [ serverRoot ];
  "hermes-e-env.age".publicKeys = [ serverRoot ];
  # Who lands in which box at hermes.netak.li (hosts/tortila/hermes-web.nix).
  "hermes-web-users.age".publicKeys = [ serverRoot ];
  # Each box's TELEGRAM_HOME_CHANNEL (hosts/tortila/hermes-box.nix).
  "hermes-phil-home.age".publicKeys = [ serverRoot ];
  "hermes-i-home.age".publicKeys = [ serverRoot ];
  "hermes-a-home.age".publicKeys = [ serverRoot ];
  "hermes-l-home.age".publicKeys = [ serverRoot ];
  "hermes-e-home.age".publicKeys = [ serverRoot ];
}
