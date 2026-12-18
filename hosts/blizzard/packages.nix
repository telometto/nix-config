{ pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    crowdsec-firewall-bouncer
    btrfs-progs
    zfs
    zfstools
    shadow
  ];
}
