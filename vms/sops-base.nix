{ inputs, ... }:
{
  imports = [
    inputs.sops-nix.nixosModules.sops
    (inputs.nix-secrets.nixosModules.sopsFileRouting or { })
  ];

  sops = {
    defaultSopsFile = inputs.nix-secrets.secrets.secretsFile;
    defaultSopsFormat = "yaml";
    age.sshKeyPaths = [ "/persist/ssh/ssh_host_ed25519_key" ];
    # /persist is mounted at service start, after the activation script runs.
    useSystemdActivation = true;
  };
}
