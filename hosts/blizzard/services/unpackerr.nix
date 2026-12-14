{
  config,
  consts,
  lib,
  ...
}:
let
  registry = import ../../../vms/vm-registry.nix { inherit consts; };
  mediaStorage = import ../../../vms/media-storage.nix;
  hostDownloads = "${mediaStorage.hostPath}/torrents";
  guestDownloads = "${mediaStorage.guestPath}/torrents";
  instances = config.sys.virtualisation.microvm.instances;
  arrNames = lib.filter (name: instances.${name}.enable) [
    "sonarr"
    "radarr"
    "readarr"
    "lidarr"
  ];
  arrUnits = map (name: "microvm@${registry.${name}.name}-vm.service") arrNames;
in
{
  sys.services.unpackerr = {
    enable = true;
    downloadDir = hostDownloads;
  };

  # Prepare the mountpoint without changing an existing directory's metadata.
  systemd.tmpfiles.rules = lib.mkIf config.sys.services.unpackerr.enable [
    "d ${mediaStorage.guestPath} - - - -"
  ];

  services.unpackerr.settings = lib.mkIf config.sys.services.unpackerr.enable (
    lib.genAttrs arrNames (name: [
      {
        url = "http://${registry.${name}.ip}:${toString registry.${name}.port}";
        paths = [ guestDownloads ];
        protocols = "torrent,TorrentDownloadProtocol";
        # Preserve original archives for qBittorrent seeding.
        delete_orig = false;
      }
    ])
  );

  systemd.services.unpackerr = lib.mkIf config.sys.services.unpackerr.enable {
    wants = arrUnits;
    after = arrUnits;
    serviceConfig = {
      # Match the paths returned by the guests without a host-wide /data mount.
      TemporaryFileSystem = [ "${mediaStorage.guestPath}:ro" ];
      BindPaths = [ "${hostDownloads}:${guestDownloads}" ];
    };
  };
}
