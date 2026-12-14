# Unpackerr on Blizzard

Unpackerr runs as a native NixOS service on Blizzard. It polls the enabled
Sonarr, Radarr, Readarr and Lidarr guests over their private registry addresses;
Lidarr is currently disabled. No additional VM, public route or firewall port
is needed. The host may already initiate connections to these guests under the
[MicroVM network policy](adr/0002-enforce-host-owned-microvm-network-policy.md).

The service privately bind-mounts `/rpool/unenc/media/data/torrents` at
`/data/torrents`, matching the paths reported by the Arr guests. An empty
`/data` mountpoint is prepared on the host; the mounts are private to the
service. Only the download tree and private temporary storage are writable.
The `unpackerr` system user runs in the shared `users` group. The local package
patch makes the configured modes minimum permissions when creating extracted
members: `0664` for files and `0775` for directories, with umask `0002`.
This grants group access even when an archive stores `0600` files or `0700`
directories. Existing downloads must already grant that group write and
directory traversal access; deployment does not recursively change ownership
or permissions.

Only torrent queue entries are processed, including both the legacy `torrent`
and newer `TorrentDownloadProtocol` protocol names. SABnzbd handles Usenet
extraction itself. Original archives remain for seeding (`delete_orig = false`);
Unpackerr removes its extracted copies after Arr imports them, using the
upstream cleanup delay. It performs one extraction at a time and logs to the
system journal. Folder watching is not enabled.

## Credentials and first start

This change prepares the service; it does not activate Blizzard or read any
existing secrets. Before starting it, provision a root-owned environment file
at `/etc/unpackerr/credentials.env` on Blizzard. Until this file exists,
systemd skips the service. Creating the file later requires an explicit start.

Create the private directory and edit the file on Blizzard:

```bash
sudo install -d -o root -g root -m 0700 /etc/unpackerr
sudo touch /etc/unpackerr/credentials.env
sudo chown root:root /etc/unpackerr/credentials.env
sudo chmod 0600 /etc/unpackerr/credentials.env
sudoedit /etc/unpackerr/credentials.env
```

Enter the API key from each enabled app's Settings → General:

```text
UN_SONARR_0_API_KEY=REPLACE_WITH_SONARR_API_KEY
UN_RADARR_0_API_KEY=REPLACE_WITH_RADARR_API_KEY
UN_READARR_0_API_KEY=REPLACE_WITH_READARR_API_KEY
```

If Lidarr is enabled later, add `UN_LIDARR_0_API_KEY` too. These environment
variable names match the single instance configured for each app. Keep real
keys out of this repository, command arguments, and Nix settings. Systemd
reads the file as root before launching the dedicated service user.

For SOPS provisioning, set `sys.services.unpackerr.environmentFile` to the
decrypted runtime file path, order the service after secret installation, and
have the secret provider restart `unpackerr.service` when it changes. The public configuration does not declare
a new secret in the private flake.

After deploying the reviewed configuration through the normal workflow:

```bash
sudo systemctl start unpackerr.service
systemctl status unpackerr.service
sudo journalctl -u unpackerr.service -n 100 --no-pager
```

Confirm all configured apps connect successfully. With a completed archived
torrent in an Arr queue, check that extraction appears under `/data/torrents`
in that guest, the import completes, and the original archives keep seeding.
Restart Unpackerr after changing the environment file. To disable extraction,
set `sys.services.unpackerr.enable = false` in Blizzard's configuration.

The pinned package is Unpackerr 0.16.1 with the local
[xtractr permissions patch](../packages/unpackerr/shared-modes.patch). The
`unpackerr` flake check extracts restrictive ZIP members and verifies read,
write and directory traversal under a distinct consumer UID sharing the GID.
It also checks that original archives and existing file/directory permissions
remain unchanged, and that extracted copies are cleaned up after mock queue
removal. This synthetic check does not replace live Arr import and seeding
verification. The upstream
[versioned configuration example](https://github.com/Unpackerr/unpackerr/blob/v0.16.1/examples/unpackerr.conf.example)
documents the array-based Arr settings and protocol names used here. The
[NixOS module](https://github.com/NixOS/nixpkgs/blob/nixos-unstable/nixos/modules/services/misc/unpackerr.nix)
generates the nonsecret TOML configuration; credentials are supplied only at
runtime.
