{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.hm.accounts.online;
  profile = "online-accounts";
  active = lib.filterAttrs (_: account: account.address != null) cfg.accounts;
  google = lib.filterAttrs (_: account: account.provider == "gmail") active;
  contacts = lib.filterAttrs (_: account: account.contacts && account.carddavUrl != null) google;
  undiscoveredContacts = lib.filterAttrs (
    _: account: account.contacts && account.carddavUrl == null
  ) google;
  pending = lib.filterAttrs (_: account: account.address == null) cfg.accounts;
  hasPrimary = lib.any (account: account.primary) (lib.attrValues active);
  first = lib.findFirst (_: true) null (lib.attrNames active);
  thunderbird = {
    enable = true;
    profiles = [ profile ];
  };
  oauth = {
    imap = {
      host = "outlook.office365.com";
      port = 993;
      authentication = "xoauth2";
      tls.enable = true;
    };
    smtp = {
      host = "smtp.office365.com";
      port = 587;
      authentication = "xoauth2";
      tls = {
        enable = true;
        useStartTls = true;
      };
    };
  };
  emailAccount =
    name: account:
    {
      inherit (account) address realName;
      userName = if account.userName == null then account.address else account.userName;
      primary = account.primary || (!hasPrimary && name == first);
      extraConfig = { inherit thunderbird; };
    }
    // (
      if account.provider == "gmail" then
        {
          flavor = "gmail.com";
          imap.authentication = "xoauth2";
          smtp.authentication = "xoauth2";
        }
      else if account.provider == "protonmail" then
        {
          imap = {
            host = "127.0.0.1";
            port = cfg.protonBridge.imapPort;
            authentication = "plain";
            tls = {
              enable = true;
              useStartTls = true;
            };
          };
          smtp = {
            host = "127.0.0.1";
            port = cfg.protonBridge.smtpPort;
            authentication = "plain";
            tls = {
              enable = true;
              useStartTls = true;
            };
          };
        }
      else
        oauth
        // lib.optionalAttrs (account.provider == "microsoft-personal") {
          smtp = oauth.smtp // {
            host = "smtp-mail.outlook.com";
          };
        }
    );
in
{
  options.hm.accounts.online = {
    enable = lib.mkEnableOption "online accounts in a separate Thunderbird profile";

    defaultRealName = lib.mkOption {
      type = lib.types.str;
      default = config.home.username;
      description = "Default sender name; supply personal details through the private nix-secrets input.";
    };

    accounts = lib.mkOption {
      default = { };
      description = "Private account inventory. Null addresses leave unconfigured slots disabled.";
      type = lib.types.attrsOf (
        lib.types.submodule (
          { config, ... }:
          {
            options = {
              provider = lib.mkOption {
                type = lib.types.enum [
                  "gmail"
                  "microsoft-work"
                  "microsoft-personal"
                  "protonmail"
                ];
                description = "Provider used to select mail server and authentication settings.";
              };
              address = lib.mkOption {
                type = lib.types.nullOr (lib.types.strMatching ".+@.+");
                default = null;
                description = "Email address, or null until supplied in the private inventory.";
              };
              realName = lib.mkOption {
                type = lib.types.str;
                default = cfg.defaultRealName;
                description = "Sender name for this account.";
              };
              userName = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Login name when different from the email address.";
              };
              primary = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = "Default sending account. With none selected, use the first configured account.";
              };
              calendar = lib.mkOption {
                type = lib.types.bool;
                default = config.provider == "gmail";
                description = "Enable this Gmail account's primary calendar in Thunderbird.";
              };
              contacts = lib.mkOption {
                type = lib.types.bool;
                default = config.provider == "gmail";
                description = "Enable this Gmail account's CardDAV address book once carddavUrl has been discovered.";
              };
              carddavUrl = lib.mkOption {
                type = lib.types.nullOr (lib.types.strMatching "https://.+");
                default = null;
                description = "Address-book collection URL discovered by Thunderbird; Google requires discovery rather than guessing this URL.";
              };
            };
          }
        )
      );
    };

    protonBridge = {
      enable = lib.mkEnableOption "Proton Mail Bridge and its setup GUI (requires a paid Mail plan)";
      imapPort = lib.mkOption {
        type = lib.types.port;
        default = 1143;
        description = "Local IMAP port shown by Proton Mail Bridge.";
      };
      smtpPort = lib.mkOption {
        type = lib.types.port;
        default = 1025;
        description = "Local SMTP port shown by Proton Mail Bridge.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          cfg.protonBridge.enable || lib.all (a: a.provider != "protonmail") (lib.attrValues active);
        message = "hm.accounts.online: configured Proton Mail accounts require protonBridge.enable.";
      }
      {
        assertion = lib.all (a: a.provider == "gmail" || !(a.calendar || a.contacts)) (
          lib.attrValues active
        );
        message = "hm.accounts.online: automatic calendar and contact configuration currently supports Gmail only.";
      }
    ];

    warnings =
      lib.optional (pending != { } || cfg.accounts == { }) ''
        Online account addresses are incomplete. Fill the private nix-secrets
        vars/online-accounts.json inventory; unconfigured slots remain disabled.
      ''
      ++ lib.optional (undiscoveredContacts != { }) ''
        Some Gmail address books need CardDAV discovery in Thunderbird. Add their
        discovered carddavUrl to the private inventory; see docs/how-to-online-accounts.md.
      '';

    programs.thunderbird = {
      enable = true;
      profiles.${profile}.isDefault = true;
    };

    # Keep the existing profile registry and all existing profiles untouched.
    # The separate launcher opens the managed profile by its directory.
    home.file.".thunderbird/profiles.ini".enable = false;
    xdg.desktopEntries.thunderbird-online-accounts = {
      name = "Thunderbird (Online Accounts)";
      genericName = "Email, calendars and contacts";
      exec = ''${lib.getExe config.programs.thunderbird.finalPackage} --no-remote --profile "${config.home.homeDirectory}/.thunderbird/${profile}" %u'';
      icon = "thunderbird";
      terminal = false;
      categories = [
        "Network"
        "Email"
      ];
    };

    hm.accounts = {
      email = {
        enable = true;
        maildirBasePath = "${config.xdg.dataHome}/mail";
        accounts = lib.mapAttrs emailAccount active;
      };
      calendar = {
        enable = true;
        basePath = "${config.xdg.dataHome}/calendars";
        accounts = lib.mapAttrs (_: account: {
          inherit (account) primary;
          remote = {
            type = "caldav";
            url = "https://apidata.googleusercontent.com/caldav/v2/${lib.escapeURL account.address}/events";
            userName = account.address;
          };
          extraConfig = { inherit thunderbird; };
        }) (lib.filterAttrs (_: account: account.calendar) google);
      };
      contact = {
        enable = true;
        basePath = "${config.xdg.dataHome}/contacts";
        accounts = lib.mapAttrs (_: account: {
          remote = {
            type = "carddav";
            url = account.carddavUrl;
            userName = account.address;
          };
          extraConfig = { inherit thunderbird; };
        }) contacts;
      };
    };

    services.protonmail-bridge.enable = cfg.protonBridge.enable;
    home.packages = lib.optional cfg.protonBridge.enable pkgs.protonmail-bridge-gui;
  };
}
