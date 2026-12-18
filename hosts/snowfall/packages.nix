{ pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    btrfs-progs
    baobab
    proton-vpn
    deja-dup
    peazip
    mat2
  ];
}
