{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.sys.users.guest;
  uid = 1666;
  personal = "/run/media/zeno/personal";
  library = "/srv/guest-seed";
  reservation = "/run/snowfall-guest-visit.lock";
  ready = "/run/snowfall-guest/allowed";
  paused = "/run/snowfall-guest/seeding";
  # The lock inode must survive RuntimeDirectory cleanup and guard restarts.
  lock = "/run/snowfall-guest.lock";
  inherit (config.services) displayManager;
  greeter = if displayManager.plasma-login-manager.enable then "plasmalogin" else "sddm";
  guestSession = role: {
    order = 9000;
    control = "requisite";
    modulePath = "${
      pkgs.runCommandCC "pam-guest-session" { buildInputs = [ config.security.pam.package ]; } ''
        mkdir -p "$out/lib/security"
        $CC -shared -fPIC -Wall -Werror '-DSYSTEMCTL="${config.systemd.package}/bin/systemctl"' ${./pam_guest_session.c} -lpam -o "$out/lib/security/pam_guest_session.so"
      ''
    }/lib/security/pam_guest_session.so";
    args = [
      lock
      ready
      role
      reservation
    ];
  };
  # Withdraw readiness first. If a PAM transaction is already past its
  # session check, retain protections even if pgrep cannot see a user yet.
  drainSessions = ''
    drain_sessions() {
      exec 9>>${lock} && ${pkgs.util-linux}/bin/flock -xn 9
    }
  '';
  # A locked password still applies to login, su, sudo and every other PAM service.
  guestLogin = {
    order = 9000;
    control = "sufficient";
    modulePath = "${config.security.pam.package}/lib/security/pam_listfile.so";
    args = [
      "item=user"
      "sense=allow"
      "file=${ready}"
      "onerr=fail"
    ];
  };
  # Only pgrep status 1 confirms that no processes matched.
  processCheck = ''
    no_processes() {
      local status=0
      pgrep "$@" >/dev/null || status=$?
      test "$status" = 1
    }
  '';
  profileRecord = "/var/lib/snowfall-guest/profile.id";
  # Match both images to the record on the system disk before mounting or
  # removing either one. Never adopt files found on a replacement drive.
  profileHelpers = ''
    base=${personal}/.snowfall-guest
    record=${profileRecord}
    test "$(findmnt -n -M ${personal} -o FSTYPE)" = btrfs
    test -d "$base"
    test ! -L "$base"
    case "$(stat -c %u:%a "$base")" in 0:700|0:2700) ;; *) exit 1 ;; esac
    images=("$base/home.img" "$base/games.img")
    check_profile() {
      local image loops uuid identity inode
      identity=$(findmnt -n -M ${personal} -o UUID)
      test -n "$identity"
      for image in "''${images[@]}"; do
        test -f "$image"
        test ! -L "$image"
        test "$(stat -c %u:%a:%h "$image")" = 0:600:1
        loops=$(losetup -j "$image")
        test -z "$loops"
        uuid=$(blkid -p -s UUID -o value "$image")
        test -n "$uuid"
        inode=$(stat -c %i "$image")
        identity+=" $inode:$uuid"
      done
      if test "$1" = create; then
        printf '%s\n' "$identity" > "$record"
      else
        test -f "$record"
        test ! -L "$record"
        test "$identity" = "$(cat "$record")"
      fi
    }
  '';
  resetService = {
    description = "Remove Snowfall Guest's managed home and writable game data";
    unitConfig = {
      ConditionPathExists = profileRecord;
      RequiresMountsFor = [ personal ];
    };
    path = with pkgs; [
      coreutils
      procps
      util-linux
    ];
    serviceConfig = {
      Type = "oneshot";
      UMask = "0077";
    };
    script = ''
      set -eu
      ${drainSessions}
      ${processCheck}
      trap 'echo "Cannot reset Guest. Check for active sessions, busy images or a mismatched profile record." >&2' ERR
      drain_sessions
      test ! -e ${paused}
      test ! -e /run/user/${toString uid}
      no_processes -u ${toString uid}
      ${profileHelpers}
      check_profile verify
      rm -- "''${images[@]}"
      rm -- "$record"
    '';
  };
  # The media parent lives on tmpfs. Keep /mnt's record on disk, since its
  # deny entry can survive reboot after a stop that retained protections.
  aclHelpers = ''
    read_acl() {
      local parent=$1 acl tag id perms
      case "$parent" in
        /mnt) record=/var/lib/snowfall-guest/mnt.acl ;;
        /run/media/zeno) record=/run/snowfall-guest-media.acl ;;
      esac
      acl=$(getfacl -acpnE "$parent") || return 1
      previous=absent
      mask=
      group=
      named=false
      while IFS=: read -r tag id perms; do
        case "$tag:$id" in
          user:${toString uid}) previous=$perms ;;
          mask:) mask=$perms ;;
          group:) group=$perms ;;
          user:?*|group:?*) named=true ;;
        esac
      done <<< "$acl"
      if [[ $previous == absent && -z $mask ]]; then previous=plain; fi
    }

    restore_acl() {
      local parent=$1 saved identity remove
      read_acl "$parent" || return 1
      test -f "$record" || return 0
      read -r identity saved < "$record" || return 1
      if [[ $previous == --- && $identity == "$(stat -c %d:%i "$parent")" ]]; then
        case "$saved" in
          plain|absent)
            remove=u:${toString uid}
            # Keep a mask required by a new named entry or changed by chmod.
            if [[ $saved == plain && $named == false && $mask == "$group" ]]; then
              remove+=,m
            fi
            setfacl -n -x "$remove" "$parent" || return 1
            ;;
          *) setfacl -n -m "u:${toString uid}:$saved" "$parent" || return 1 ;;
        esac
      fi
      rm -f "$record"
    }
  '';
  python = pkgs.python3.withPackages (ps: [ ps.vdf ]);
in
{
  options.sys.users.guest = {
    enable = lib.mkEnableOption "Snowfall's shared Plasma guest (disabling deletes the managed profile)";
    homeMiB = lib.mkOption {
      type = lib.types.ints.between 32 1048576;
      default = 32768;
      description = "Persistent guest home size at creation in MiB.";
    };
    tmpMiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8192;
      description = "Shared limit in MiB for guest temporary files and shared memory.";
    };
    gamesMiB = lib.mkOption {
      type = lib.types.ints.between 32 1048576;
      default = 262144;
      description = "Maximum writable game storage at creation in MiB.";
    };
  };

  # Disabling erases the managed profile but preserves the seed library.
  config = lib.mkMerge [
    { sys.users.guest.enable = lib.mkDefault true; }
    (lib.mkIf (!cfg.enable) {
      systemd.services.snowfall-guest-purge = resetService // {
        wantedBy = [ "multi-user.target" ];
      };
    })
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion =
            (displayManager.plasma-login-manager.enable != displayManager.sddm.enable)
            && config.services.desktopManager.plasma6.enable
            && config.services.resolved.enable
            && config.fileSystems.${personal}.fsType == "btrfs";
          message = "Snowfall Guest requires Plasma Login Manager or SDDM, Plasma, resolved and the personal Btrfs mount.";
        }
        {
          assertion =
            config.users.users.guest.extraGroups == [ ]
            && config.users.users.guest.openssh.authorizedKeys.keys == [ ]
            && config.users.users.guest.hashedPassword == "!"
            && !(lib.elem "guest" config.users.groups.wheel.members);
          message = "Guest must remain unprivileged with a locked password and no SSH keys.";
        }
      ];

      users = {
        groups.guest-seed = { };
        users.guest-seed = {
          isSystemUser = true;
          group = "guest-seed";
          hashedPassword = "!";
          shell = "${pkgs.shadow}/bin/nologin";
        };
        groups.guest.gid = uid;
        users.guest = {
          inherit uid;
          description = "Guest";
          group = "guest";
          isNormalUser = true;
          linger = false;
          createHome = false;
          home = "/home/snowfall-guest";
          homeMode = "0700";
          hashedPassword = "!";
          autoSubUidGidRange = false;
          packages = [ pkgs.firefox ];
        };
      };
      services.openssh.settings.DenyUsers = [
        "guest"
        "guest-seed"
      ];
      # Fixed-output builds run under a builder UID outside the guest firewall.
      nix.settings.allowed-users = builtins.filter (name: name != "guest" && name != "guest-seed") (
        builtins.attrNames config.users.users
      );
      security.pam.services = {
        ${greeter}.rules = {
          auth.snowfall-guest = guestLogin;
          session.snowfall-guest = guestSession "greeter";
        };
        kde.rules.auth.snowfall-guest = guestLogin;
        systemd-user.rules.session.snowfall-guest = guestSession "manager";
      };

      # Do not give an active-seat guest control over other disks or host networking.
      security.polkit.extraConfig = lib.mkBefore ''
        polkit.addRule(function(action, subject) {
          if (subject.user == "guest" && (
            action.id == "org.freedesktop.login1.set-self-linger" ||
            action.id == "org.freedesktop.login1.set-user-linger" ||
            action.id.indexOf("org.freedesktop.udisks2.") == 0 ||
            action.id.indexOf("org.freedesktop.NetworkManager.") == 0 ||
            action.id.indexOf("org.freedesktop.systemd1.") == 0 ||
            action.id.indexOf("org.freedesktop.accounts.") == 0 ||
            action.id.indexOf("org.freedesktop.Flatpak.") == 0
          )) return polkit.Result.NO;
        });
      '';

      # BlueZ allows local clients to persist trusted devices without Polkit.
      services.dbus.packages = [
        (pkgs.writeTextFile {
          name = "snowfall-guest-bluez";
          destination = "/share/dbus-1/system.d/snowfall-guest-bluez.conf";
          text = ''
            <busconfig>
              <policy user="guest">
                <deny send_destination="org.bluez"/>
              </policy>
            </busconfig>
          '';
        })
      ];

      systemd.user.services.snowfall-guest-notice = {
        description = "Explain the shared Guest desktop at login";
        wantedBy = [ "graphical-session.target" ];
        partOf = [ "graphical-session.target" ];
        unitConfig.ConditionUser = "guest";
        serviceConfig.ExecStart = lib.concatStringsSep " " [
          "${pkgs.kdePackages.kdialog}/bin/kdialog"
          ''--title "Shared Guest account"''
          ''--msgbox "Anyone can unlock this desktop. Files, settings and signed-in accounts stay here after logout. Avoid sensitive information and sign out of Steam, websites and other apps before leaving."''
        ];
      };

      systemd.services = {
        snowfall-guest-reset = resetService;
        # tailscaled can dial on a caller's behalf. Protect its socket
        # directory before the daemon listens, including after restarts.
        tailscaled = lib.mkIf config.services.tailscale.enable {
          serviceConfig.ExecStartPre = [
            "${pkgs.acl}/bin/setfacl -m u:${toString uid}:--- /run/tailscale"
          ];
        };
        # logind may discover a stale linger file before linger-users clears it.
        "user@${toString uid}" = {
          overrideStrategy = "asDropin";
          requires = [ "snowfall-guest.service" ];
          requisite = [ "snowfall-guest-visit.service" ];
          partOf = [ "snowfall-guest-visit.service" ];
          after = [
            "snowfall-guest.service"
            "snowfall-guest-visit.service"
          ];
        };
        # Keep the host's iptables firewall and Sandfly rules intact. A dedicated
        # nft table is replaced atomically and stays in force across firewall reloads.
        snowfall-guest = {
          description = "Prepare isolated storage and network access before admitting Guest";
          wantedBy = [ "multi-user.target" ];
          before = [ "display-manager.service" ];
          after = [
            "local-fs.target"
            "firewall.service"
          ];
          unitConfig.RequiresMountsFor = [
            personal
            "/home/zeno"
          ];
          path = with pkgs; [
            acl
            coreutils
            nftables
            procps
            util-linux
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            RuntimeDirectory = "snowfall-guest";
            StateDirectory = "snowfall-guest";
          };
          script = ''
            set -eu
            touch ${lock} ${reservation}
            chmod 0600 ${lock} ${reservation}
            # Never adopt a legacy profile.
            test ! -e /home/guest
            mkdir -p /home/snowfall-guest /srv/guest-steam
            for path in /home/snowfall-guest /srv/guest-steam; do
              test ! -L "$path"
              test "$(stat -c %u "$path")" = 0
            done
            ${lib.optionalString config.services.tailscale.enable ''
              # An already-running daemon can predate the unit override.
              mkdir -p /run/tailscale
              setfacl -m u:${toString uid}:--- /run/tailscale
            ''}
            test "$(stat -c %a /home/zeno)" = 700
            test "$(findmnt -n -M ${personal} -o FSTYPE)" = btrfs
            for parent in /run/media/zeno /mnt; do
              test "$(stat -c %u "$parent")" = 0
            done
            base=${personal}/.snowfall-guest
            if ! test -e "$base"; then
              mkdir -m 0700 "$base"
            fi
            # The parent on Snowfall has setgid, which newly created directories inherit.
            case "$(stat -c %u:%a "$base")" in 0:700|0:2700) ;; *) exit 1 ;; esac
            test -d "$base"
            test ! -L "$base"
            if ! test -e "$base/SeedLibrary"; then
              install -d -m 0700 -o guest-seed -g guest-seed "$base/SeedLibrary"
            fi
            test "$(stat -c %u:%g "$base/SeedLibrary")" = "$(id -u guest-seed):$(id -g guest-seed)"
            test ! -L "$base/SeedLibrary"
            test -d "$base/SeedLibrary"
            mkdir -p ${library}

            # ExecStop is skipped on startup failure. Only undo our own edits.
            ${aclHelpers}
            changed=()
            tables=$(nft list tables)
            mounted=false
            previous_table=
            if grep -Fxq 'table inet snowfall_guest' <<< "$tables"; then
              previous_table=$(nft -n list table inet snowfall_guest)
            fi
            loaded=false
            ${processCheck}
            ${drainSessions}
            rollback() {
              set +e
              # Keep protections if a session is active or its status is unknown.
              drain_sessions || return 0
              no_processes -u ${toString uid} || return 0
              if "$mounted"; then umount ${library}; fi
              if "$loaded"; then
                printf '%s\n' 'delete table inet snowfall_guest' "$previous_table" | nft -f -
              fi
              for parent in "''${changed[@]}"; do restore_acl "$parent"; done
            }
            trap rollback EXIT
            # A retained deny already protects this parent. Keep its original
            # record for a later clean stop and leave it alone on rollback.
            for parent in /run/media/zeno /mnt; do
              read_acl "$parent"
              if [[ $previous == --- ]]; then continue; fi
              identity=$(stat -c %d:%i "$parent")
              printf '%s %s\n' "$identity" "$previous" > "$record"
              setfacl -n -m u:${toString uid}:--- "$parent"
              changed+=("$parent")
            done
            if ! mountpoint -q ${library}; then
              mount --bind -o nosuid,nodev "$base/SeedLibrary" ${library}
              mounted=true
            fi
            test "$base/SeedLibrary" -ef ${library}
            printf 'guest\n' > ${ready}.new
            nft --define guest_uid=${toString uid} -f ${./guest.nft}
            loaded=true
            mv -T ${ready}.new ${ready}
            trap - EXIT
          '';
          preStop = ''
            rm -f ${ready}
            ${processCheck}
            ${drainSessions}
            if drain_sessions && no_processes -u ${toString uid}; then
              if mountpoint -q ${library}; then umount ${library}; fi
              nft delete table inet snowfall_guest
              ${aclHelpers}
              restore_acl /mnt
              restore_acl /run/media/zeno
            fi
          '';
        };

        # The greeter and user manager join these mounts through PAM.
        snowfall-guest-visit = {
          description = "Mount the shared Snowfall Guest desktop";
          after = [ "snowfall-guest.service" ];
          requisite = [ "snowfall-guest.service" ];
          path = with pkgs; [
            coreutils
            e2fsprogs
            procps
            systemd
            util-linux
          ];
          serviceConfig = {
            Type = "notify";
            NotifyAccess = "all";
            RuntimeDirectory = "snowfall-guest-visit";
            RuntimeDirectoryMode = "0700";
            PrivateMounts = true;
            UMask = "0077";
          };
          script = ''
            set -eu
            exec 8>>${lock}
            flock -sn 8
            ${processCheck}
            no_processes -u ${toString uid}
            # Let logind finish the previous session before admitting another.
            test ! -e /run/user/${toString uid}
            test -f ${ready}
            mountpoint -q ${library}
            root=/run/snowfall-guest-visit
            storage=$root/storage
            mkdir -p "$storage"
            mount -t tmpfs -o nosuid,nodev,mode=0700,size=${toString cfg.tmpMiB}M tmpfs "$storage"
            mkdir "$storage"/{tmp,var-tmp,shm,lower,disk}
            chmod 1777 "$storage"/{tmp,var-tmp,shm}
            for name in tmp var-tmp shm; do
              case "$name" in
                tmp) target=/tmp ;;
                var-tmp) target=/var/tmp ;;
                shm) target=/dev/shm ;;
              esac
              mount --bind "$storage/$name" "$target"
            done

            # Keep the reflinked seed inaccessible on the host. Map its
            # ownership only in the read-only lower layer of this visit.
            owner=$(id -u guest-seed)
            group=$(id -g guest-seed)
            mount --bind -o "ro,X-mount.idmap=u:$owner:${toString uid}:1 g:$group:${toString uid}:1" ${library} "$storage/lower"

            ${profileHelpers}
            if test ! -e "$record"; then
              test ! -L "$record"
              available=$(df -BM --output=avail "$base" | tail -1 | tr -cd 0-9)
              home=${toString cfg.homeMiB}
              games=${toString cfg.gamesMiB}
              limit=$(( (available - home) / 2 ))
              if (( games > limit )); then games=$limit; fi
              test "$games" -ge 32
              # Refuse to truncate unknown files, even after interrupted setup.
              for image in "''${images[@]}"; do
                test ! -e "$image"
                test ! -L "$image"
              done
              for image in "''${images[@]}"; do
                size=$games
                if [[ $image == "$base/home.img" ]]; then size=$home; fi
                truncate -s "''${size}M" "$image"
                mkfs.ext4 -q -m 0 -F "$image"
              done
              check_profile create
            else
              check_profile verify
            fi
            for image in "''${images[@]}"; do
              # e2fsck returns 1 when all errors were corrected.
              e2fsck -p "$image" || test "$?" = 1
            done
            mount -t ext4 -o loop,nosuid,nodev "$base/home.img" /home/snowfall-guest
            chown guest:guest /home/snowfall-guest
            chmod 0700 /home/snowfall-guest
            mount -t ext4 -o loop,nosuid,nodev "$base/games.img" "$storage/disk"
            mkdir -p "$storage/disk"/{upper,work}
            chown guest:guest "$storage/disk/upper"
            mount -t overlay overlay -o "nosuid,nodev,index=off,metacopy=off,redirect_dir=off,lowerdir=$storage/lower,upperdir=$storage/disk/upper,workdir=$storage/disk/work" /srv/guest-steam

            touch "$storage/ready"
            ln -s /proc/$$/ns/mnt "$root/namespace"
            systemd-notify --ready
            exec sleep infinity
          '';
        };

        # Only an administrator can start this unit. The copier itself runs
        # unprivileged with a private read-only view of the installation files.
        snowfall-guest-seed = {
          description = "Reflink installed Steam games for Guest";
          requires = [ "snowfall-guest.service" ];
          after = [ "snowfall-guest.service" ];
          path = [ pkgs.procps ];
          # Never expose the private source bind to the interactive UID.
          serviceConfig = {
            Type = "oneshot";
            User = "guest-seed";
            Group = "guest-seed";
            UMask = "0077";
            ExecStartPre = "+${pkgs.writeShellScript "guest-seed-pause" ''
              set -eu
              ${pkgs.coreutils}/bin/mv ${ready} ${paused}
              ${processCheck}
              ${drainSessions}
              if ! drain_sessions || ! no_processes -u guest || ! no_processes -u zeno -x steam; then
                echo 'Cannot confirm that Guest is logged out and Steam has exited.' >&2
                exit 1
              fi
            ''}";
            ExecStopPost = "+${pkgs.writeShellScript "guest-seed-resume" ''
              if test -f ${paused}; then ${pkgs.coreutils}/bin/mv ${paused} ${ready}; fi
            ''}";
            ExecStart = "${python}/bin/python3 -I ${./seed.py} /run/guest-source ${library}";
            BindReadOnlyPaths = [ "${personal}/SteamLibrary/steamapps:/run/guest-source" ];
            InaccessiblePaths = [
              "-/run/guest-source/compatdata"
              "-/run/guest-source/workshop"
            ];
            ReadWritePaths = [ library ];
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateNetwork = true;
            PrivateTmp = true;
            NoNewPrivileges = true;
          };
        };
      };
    })
  ];
}
