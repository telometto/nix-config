# Pure deployment declaration: selecting this output never deploys a system.
{
  deployLib,
  configuration,
  hostname,
  sshUser,
}:
assert
  builtins.isString sshUser
  && sshUser != "root"
  && builtins.match "[a-z_][a-z0-9_-]*" sshUser != null;
{
  inherit hostname sshUser;
  interactiveSudo = true;
  # Keep deploy-rs' native sudo command: this pin adds stdin/prompt flags to
  # that default for interactiveSudo, but not to an explicit custom command.
  sshOpts = [
    "-o"
    "StrictHostKeyChecking=yes"
    "-o"
    "ForwardAgent=no"
  ];
  remoteBuild = false;
  autoRollback = true;
  magicRollback = true;
  activationTimeout = 600;
  confirmTimeout = 60;
  # Provisioned by Blizzard's tmpfiles policy; only root may signal the waiter.
  tempPath = "/run/deploy-rs";
  profiles.system = {
    user = "root";
    path = deployLib.activate.nixos configuration;
  };
}
