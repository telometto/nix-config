# Public-only evaluation with locked inputs, without reading private identities:
# nix eval --offline --impure --json --expr '
#   let
#     lock = builtins.fromJSON (builtins.readFile ./flake.lock);
#     source = name: builtins.fetchTree lock.nodes.${lock.nodes.${lock.root}.inputs.${name}}.locked;
#   in (import ./tests/online-accounts.nix {
#     pkgs = import (source "nixpkgs") { system = "x86_64-linux"; };
#     hmStable = source "hm-stable";
#   }).cases'
{ pkgs, hmStable }:
let
  inherit (pkgs) lib;
  hm = import "${hmStable}/lib" { inherit lib; };
  make =
    extra:
    (hm.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        ../home/accounts/online.nix
        ../home/accounts/email.nix
        ../home/accounts/calendar.nix
        ../home/accounts/contact.nix
        {
          options.hm.security.sops = {
            enable = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            secrets = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
          };
          config = {
            home = {
              username = "online-accounts-fixture";
              homeDirectory = "/tmp/online-accounts-fixture";
              stateVersion = "26.11";
            };
            programs.ssh.enableDefaultConfig = false;
          };
        }
        extra
      ];
    }).config;
  inventory =
    (lib.genAttrs (map (i: "gmail-${toString i}") (lib.range 1 5)) (name: {
      provider = "gmail";
      address = "${name}+fixture@example.invalid";
      carddavUrl = "https://contacts.example.invalid/${name}/";
    }))
    // {
      microsoft-work = {
        provider = "microsoft-work";
        address = "work@example.invalid";
        userName = "work-login@example.invalid";
      };
      microsoft-personal-1 = {
        provider = "microsoft-personal";
        address = "personal-1@example.invalid";
      };
      microsoft-personal-2 = {
        provider = "microsoft-personal";
        address = "personal-2@example.invalid";
      };
      protonmail = {
        provider = "protonmail";
        address = "proton@example.invalid";
      };
    };
  enabled = make {
    hm.accounts.online = {
      enable = true;
      accounts = inventory;
      protonBridge.enable = true;
    };
  };
  twoGoogleAccounts = make {
    hm.accounts.online = {
      enable = true;
      accounts = lib.getAttrs [
        "gmail-1"
        "gmail-2"
      ] inventory;
    };
  };
  disabled = make { };
  incomplete = make {
    hm.accounts.online = {
      enable = true;
      accounts = inventory // {
        gmail-1 = inventory.gmail-1 // {
          address = null;
        };
      };
      protonBridge.enable = true;
    };
  };
  withoutBridge = make {
    hm.accounts.online = {
      enable = true;
      accounts = inventory;
    };
  };
  explicitPrimary = make {
    hm.accounts.online = {
      enable = true;
      accounts = inventory // {
        microsoft-work = inventory.microsoft-work // {
          primary = true;
        };
      };
      protonBridge.enable = true;
    };
  };
  undiscovered = make {
    hm.accounts.online = {
      enable = true;
      accounts = inventory // {
        gmail-1 = inventory.gmail-1 // {
          carddavUrl = null;
        };
      };
      protonBridge.enable = true;
    };
  };
  text = enabled.home.file.".thunderbird/online-accounts/user.js".text;
  googleId = builtins.hashString "sha256" "gmail-1";
  invalid = cfg: lib.any (a: !a.assertion) cfg.assertions;
  hasPackage = name: cfg: lib.any (p: lib.getName p == name) cfg.home.packages;
  calendarHasMatchingMailIdentity =
    cfg: name:
    let
      id = builtins.hashString "sha256" name;
      prefs = cfg.home.file.".thunderbird/online-accounts/user.js".text;
    in
    lib.hasInfix ''user_pref("calendar.registry.calendar_${id}.imip.identity.key", "id_${id}");'' prefs
    && lib.hasInfix ''user_pref("mail.identity.id_${id}.useremail", "${cfg.accounts.email.accounts.${name}.address}");'' prefs;
  cases = {
    validConfiguration = !invalid enabled;
    requestedInventory = builtins.length (lib.attrNames enabled.accounts.email.accounts) == 9;
    googleCalendars = builtins.length (lib.attrNames enabled.accounts.calendar.accounts) == 5;
    googleContacts = builtins.length (lib.attrNames enabled.accounts.contact.accounts) == 5;
    googleOAuth = lib.hasInfix ''user_pref("mail.server.server_${googleId}.authMethod", 10);'' text;
    googleCalDav =
      enabled.accounts.calendar.accounts.gmail-1.remote.url
      == "https://apidata.googleusercontent.com/caldav/v2/gmail-1%2Bfixture%40example.invalid/events";
    googleCalendarIdentities =
      !invalid twoGoogleAccounts
      && lib.all (calendarHasMatchingMailIdentity twoGoogleAccounts) [
        "gmail-1"
        "gmail-2"
      ];
    googleCalendarIdentitiesWithMicrosoftDefault =
      !invalid explicitPrimary
      &&
        lib.hasInfix
          ''user_pref("mail.accountmanager.defaultaccount", "account_${builtins.hashString "sha256" "microsoft-work"}");''
          explicitPrimary.home.file.".thunderbird/online-accounts/user.js".text
      && lib.all (calendarHasMatchingMailIdentity explicitPrimary) [
        "gmail-1"
        "gmail-2"
      ];
    googleCardDav =
      enabled.accounts.contact.accounts.gmail-1.remote.url == inventory.gmail-1.carddavUrl;
    cardDavRequiresDiscovery =
      !(undiscovered.accounts.contact.accounts ? gmail-1) && undiscovered.warnings != [ ];
    microsoftPersonalSmtp =
      enabled.accounts.email.accounts.microsoft-personal-1.smtp.host == "smtp-mail.outlook.com";
    microsoftWorkSmtp =
      enabled.accounts.email.accounts.microsoft-work.smtp.host == "smtp.office365.com";
    microsoftSeparateLogin =
      enabled.accounts.email.accounts.microsoft-work.userName == "work-login@example.invalid";
    microsoftOAuth =
      enabled.accounts.email.accounts.microsoft-work.imap.authentication == "xoauth2"
      && enabled.accounts.email.accounts.microsoft-personal-1.smtp.authentication == "xoauth2";
    bridgeLoopback =
      enabled.accounts.email.accounts.protonmail.imap.host == "127.0.0.1"
      && enabled.accounts.email.accounts.protonmail.smtp.host == "127.0.0.1";
    bridgeTls =
      enabled.accounts.email.accounts.protonmail.imap.tls.useStartTls
      && enabled.accounts.email.accounts.protonmail.smtp.tls.useStartTls;
    bridgeServiceAndGui =
      enabled.services.protonmail-bridge.enable && hasPackage "protonmail-bridge-gui" enabled;
    noBuildTimePasswords =
      lib.all (a: a.passwordCommand == null) (lib.attrValues enabled.accounts.email.accounts)
      && enabled.hm.security.sops.secrets == { };
    existingProfileRegistryPreserved = !enabled.home.file.".thunderbird/profiles.ini".enable;
    separateProfileLauncher = lib.hasInfix ''--profile "/tmp/online-accounts-fixture/.thunderbird/online-accounts"'' enabled.xdg.desktopEntries.thunderbird-online-accounts.exec;
    unconfiguredSlotOmitted =
      !(incomplete.accounts.email.accounts ? gmail-1)
      && !(incomplete.accounts.calendar.accounts ? gmail-1)
      && incomplete.warnings != [ ];
    primaryFallback = incomplete.accounts.email.accounts.gmail-2.primary;
    primarySelection =
      explicitPrimary.accounts.email.accounts.microsoft-work.primary
      && !explicitPrimary.accounts.email.accounts.gmail-1.primary;
    protonRequiresBridge = !(builtins.tryEval withoutBridge.home.username).success;
    disabledIsInert =
      !disabled.programs.thunderbird.enable
      && !disabled.services.protonmail-bridge.enable
      && disabled.accounts.email.accounts == { }
      && !(disabled.xdg.desktopEntries ? thunderbird-online-accounts);
  };
  failures = lib.attrNames (lib.filterAttrs (_: passed: !passed) cases);
in
assert lib.assertMsg (
  failures == [ ]
) "Online account contracts failed: ${lib.concatStringsSep ", " failures}";
pkgs.runCommand "online-accounts-tests" { passthru = { inherit cases; }; } ''
  touch "$out"
''
