{
  config,
  VARS,
  consts,
  ...
}:
let
  reg = (import ./vm-registry.nix { inherit consts; }).trigger;
  inherit (config.sops) secrets;
  whitelistedEmailsFile = secrets."trigger/whitelisted_emails".path;
in
{
  imports = [
    ./base.nix
    ../modules/services/trigger.nix
    ./sops-base.nix
    (import ./mkMicrovmConfig.nix (
      reg
      // {
        volumes = [
          {
            mountPoint = "/var/lib/trigger";
            image = "trigger-state.img";
            size = 102400; # 100 GiB — holds Docker images, named volumes, Postgres, ClickHouse, MinIO
          }
        ];
      }
    ))
  ];

  # After first boot, extract this VM's age key and add it to .sops.yaml:
  #   ssh admin@10.100.0.80 "sudo ssh-keygen -y -f /persist/ssh/ssh_host_ed25519_key" | ssh-to-age
  # Then re-encrypt nix-secrets.
  sops = {
    secrets = {
      "trigger/session_secret".mode = "0400";
      "trigger/magic_link_secret".mode = "0400";
      "trigger/encryption_key".mode = "0400";
      "trigger/managed_worker_secret".mode = "0400";
      "trigger/registry_password".mode = "0400";
      "trigger/minio_password".mode = "0400";
      "trigger/postgres_password".mode = "0400";
      "trigger/clickhouse_password".mode = "0400";
      "trigger/whitelisted_emails".mode = "0400";
      "gmail/trigger_dev".mode = "0400";
    };
  };

  sys.services.trigger = {
    enable = true;
    inherit (reg) port;
    appOrigin = "https://triggers.${VARS.domains.public}";

    smtp = {
      enable = true;
      host = "smtp.gmail.com";
      port = 587;
      username = VARS.svc.trigger.username;
      fromEmail = VARS.svc.trigger.username;
      passwordFile = secrets."gmail/trigger_dev".path;
    };

    auth = {
      inherit whitelistedEmailsFile;
      adminEmailsFile = whitelistedEmailsFile;
    };

    secrets = {
      sessionSecretFile = secrets."trigger/session_secret".path;
      magicLinkSecretFile = secrets."trigger/magic_link_secret".path;
      encryptionKeyFile = secrets."trigger/encryption_key".path;
      managedWorkerSecretFile = secrets."trigger/managed_worker_secret".path;
      registryPasswordFile = secrets."trigger/registry_password".path;
      minioPasswordFile = secrets."trigger/minio_password".path;
      postgresPasswordFile = secrets."trigger/postgres_password".path;
      clickhousePasswordFile = secrets."trigger/clickhouse_password".path;
    };
  };
}
