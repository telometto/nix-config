{ ... }:
{
  # TODO: temporary: keep disabled until pilot networking is validated
  # alongside the production MicroVMs.
  sys.virtualisation.actualPilot = {
    enable = false;
    nodeIP = "192.168.2.100";
  };
}
