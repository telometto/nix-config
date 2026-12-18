{
  lib,
  config,
  pkgs,
  ...
}:
let
  base = with pkgs; [
    bash-completion
    zsh-autocomplete
    blesh
    coreutils-full
    util-linux
    curl
    eza
    p7zip
    xclip
    lsof
    envsubst
    tree
    ffmpeg
    jq
  ];

  networking =
    with pkgs;
    lib.optional (config.networking.hostName != "kaizer") cloudflared
    ++ [
      realmd
      nettools
      wget
      wireguard-tools
      bridge-utils
      nixos-firewall-tool
    ];

  system = with pkgs; [
    lm_sensors
    kexec-tools
    linuxHeaders
    rng-tools
    smartmontools
    rsync
    vulkan-tools
    pciutils
  ];

  development = with pkgs; [
    git # required for the system to be able to perform autoupdates
    automake
    clang
    cmake
    autoconf
    pipx
  ];

  storage = with pkgs; [
    libnfs
    nfs-utils
    fuse3
    usbutils
    udiskie
    udisks
  ];

  containers = with pkgs; [
    podman-compose
    podman-tui
  ];

  security = with pkgs; [
    sbctl
    tpm2-tools
  ];
in
{
  environment.systemPackages = lib.concatLists [
    base
    networking
    system
    development
    storage
    containers
    security
  ];

  fonts = {
    enableDefaultPackages = true;
    fontDir.enable = true;

    packages =
      with pkgs;
      [
        google-fonts
        ibm-plex
        meslo-lgs-nf
      ]
      ++ (with nerd-fonts; [
        ubuntu
        inconsolata
        mononoki
        fira-code
        tinos
      ])
      ++ [
        noto-fonts
        noto-fonts-color-emoji
        noto-fonts-cjk-sans
        noto-fonts-cjk-serif
      ];
  };

  nixpkgs.config.allowUnfree = lib.mkDefault true;
}
