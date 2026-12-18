{ pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    btrfs-progs
    baobab
    brightnessctl
    proton-vpn
    deja-dup
    peazip
    mat2
  ];
}
