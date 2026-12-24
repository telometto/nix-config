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
  library = "/srv/guest-steam";
  ready = "/run/snowfall-guest/allowed";
  paused = "/run/snowfall-guest/seeding";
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
  options.sys.users.guest.enable = lib.mkEnableOption "Snowfall's persistent Plasma guest";

  # Toggle this switch for visits. Disabling preserves the home and the game library.
  config = lib.mkMerge [
    { sys.users.guest.enable = lib.mkDefault true; }
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion =
            config.services.displayManager.sddm.enable
            && config.services.desktopManager.plasma6.enable
            && config.services.resolved.enable
            && config.fileSystems.${personal}.fsType == "btrfs";
          message = "Snowfall Guest requires SDDM, Plasma, resolved and the personal Btrfs mount.";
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

      users.groups.guest.gid = uid;
      users.users.guest = {
        inherit uid;
        description = "Guest";
        group = "guest";
        isNormalUser = true;
        homeMode = "0700";
        hashedPassword = "!";
        autoSubUidGidRange = false;
        packages = [ pkgs.firefox ];
      };
      services.openssh.settings.DenyUsers = [ "guest" ];
      security.pam.services = {
        sddm.rules.auth.snowfall-guest = guestLogin;
        kde.rules.auth.snowfall-guest = guestLogin;
      };

      # Do not give an active-seat guest control over other disks or host networking.
      security.polkit.extraConfig = lib.mkBefore ''
        polkit.addRule(function(action, subject) {
          if (subject.user == "guest" && (
            action.id.indexOf("org.freedesktop.udisks2.") == 0 ||
            action.id.indexOf("org.freedesktop.NetworkManager.") == 0 ||
            action.id.indexOf("org.freedesktop.systemd1.") == 0 ||
            action.id.indexOf("org.freedesktop.accounts.") == 0 ||
            action.id.indexOf("org.freedesktop.Flatpak.") == 0
          )) return polkit.Result.NO;
        });
      '';

      # Keep the host's iptables firewall and Sandfly rules intact. A dedicated
      # nft table is replaced atomically and stays in force across firewall reloads.
      systemd.services.snowfall-guest = {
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
          if ! test -e "$base/SteamLibrary"; then
            install -d -m 0700 -o guest -g guest "$base/SteamLibrary"
          fi
          test "$(stat -c %u:%g "$base/SteamLibrary")" = ${toString uid}:${toString uid}
          test ! -L "$base/SteamLibrary"
          test -d "$base/SteamLibrary"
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
          rollback() {
            set +e
            # Keep protections if a session is active or its status is unknown.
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
            mount --bind -o nosuid,nodev "$base/SteamLibrary" ${library}
            mounted=true
          fi
          test "$base/SteamLibrary" -ef ${library}
          printf 'guest\n' > ${ready}.new
          nft --define guest_uid=${toString uid} -f ${./guest.nft}
          loaded=true
          mv -T ${ready}.new ${ready}
          trap - EXIT
        '';
        preStop = ''
          rm -f ${ready}
          ${processCheck}
          if no_processes -u ${toString uid}; then
            if mountpoint -q ${library}; then umount ${library}; fi
            nft delete table inet snowfall_guest
            ${aclHelpers}
            restore_acl /mnt
            restore_acl /run/media/zeno
          fi
        '';
      };

      # Only an administrator can start this unit. The copier itself runs
      # unprivileged with a private read-only view of the installation files.
      systemd.services.snowfall-guest-seed = {
        description = "Reflink installed Steam games for Guest";
        requires = [ "snowfall-guest.service" ];
        after = [ "snowfall-guest.service" ];
        path = [ pkgs.procps ];
        # Do not expose the private source mount to another process running
        # under the same UID. Block fresh graphical logins until copying ends.
        serviceConfig = {
          Type = "oneshot";
          User = "guest";
          Group = "guest";
          UMask = "0077";
          ExecStartPre = "+${pkgs.writeShellScript "guest-seed-pause" ''
            set -eu
            ${pkgs.coreutils}/bin/mv ${ready} ${paused}
            ${processCheck}
            if ! no_processes -u guest || ! no_processes -u zeno -x steam; then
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
    })
  ];
}
