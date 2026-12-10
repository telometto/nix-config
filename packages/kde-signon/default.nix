{
  lib,
  stdenv,
  fetchFromGitLab,
  kdePackages,
  pkg-config,
  libnotify,
  libproxy,
  symlinkJoin,
  makeWrapper,
}:
let
  qt = kdePackages;
  oauth2 = stdenv.mkDerivation {
    pname = "signon-plugin-oauth2";
    version = "0.25-unstable-2023-10-15";
    # Match the Qt6 port used by the pinned signond package.
    src = fetchFromGitLab {
      owner = "nicolasfella";
      repo = "signon-plugin-oauth2";
      rev = "fab698862466994a8fdc9aa335c87b4f05430ce6";
      hash = "sha256-KCBLaqQdBkb6KfVKMmFSLOiXx3rUiEmK41Bc3mi86Ls=";
    };
    nativeBuildInputs = [
      qt.qmake
      pkg-config
    ];
    buildInputs = [
      qt.qtbase
      qt.signond
    ];
    qmakeFlags = [
      "PREFIX=${placeholder "out"}"
      "LIBDIR=${placeholder "out"}/lib"
      "SIGNON_PLUGINS_DIR=${placeholder "out"}/lib/signon"
      "CONFIG+=nomake_tests"
    ];
    dontWrapQtApps = true;
    meta = {
      description = "Qt6 OAuth authentication plugin for SignOn";
      homepage = "https://gitlab.com/accounts-sso/signon-plugin-oauth2";
      license = lib.licenses.lgpl21Only;
      platforms = lib.platforms.linux;
    };
  };
  ui = stdenv.mkDerivation {
    pname = "signon-ui";
    version = "0.17-unstable-2023-10-16";
    src = fetchFromGitLab {
      owner = "accounts-sso";
      repo = "signon-ui";
      rev = "eef943f0edf3beee8ecb85d4a9dae3656002fc24";
      hash = "sha256-L37nypdrfg3ZGZE4uGtFoJlzNbFgTVgA36zCgzvzk6E=";
    };
    nativeBuildInputs = [
      qt.qmake
      pkg-config
      qt.wrapQtAppsHook
    ];
    buildInputs = [
      qt.qtbase
      qt.qtwebengine
      qt.qtdeclarative
      qt.accounts-qt
      libnotify
      libproxy
      qt.signond
    ];
    qmakeFlags = [
      "src/signon-ui.pro"
      "PREFIX=${placeholder "out"}"
      "LIBDIR=${placeholder "out"}/lib"
    ];
    # The upstream service contains an Ubuntu-specific /usr/bin fallback.
    postInstall = ''
      cat > "$out/share/dbus-1/services/com.nokia.singlesignonui.service" <<EOF
      [D-BUS Service]
      Name=com.nokia.singlesignonui
      Exec=$out/bin/signon-ui
      EOF
    '';
    meta = {
      description = "Qt6 authentication UI for SignOn";
      homepage = "https://gitlab.com/accounts-sso/signon-ui";
      license = lib.licenses.gpl3Only;
      platforms = lib.platforms.linux;
    };
  };
  plugins = symlinkJoin {
    name = "signon-authentication-plugins";
    paths = [
      "${qt.signond}/lib/signon"
      "${oauth2}/lib/signon"
    ];
  };
in
symlinkJoin {
  name = "signond-with-oauth2-${qt.signond.version}";
  paths = [
    qt.signond
    oauth2
    ui
  ];
  nativeBuildInputs = [ makeWrapper ];
  postBuild = ''
    for program in signond signonpluginprocess; do
      wrapProgram "$out/bin/$program" \
        --set SSO_PLUGINS_DIR ${plugins} \
        --prefix PATH : "$out/bin"
    done
    service=share/dbus-1/services/com.google.code.AccountsSSO.SingleSignOn.service
    rm "$out/$service"
    substitute ${qt.signond}/$service "$out/$service" \
      --replace-fail ${qt.signond}/bin/signond "$out/bin/signond"
  '';
  passthru = {
    inherit oauth2 ui plugins;
    unwrapped = qt.signond;
  };
  meta = {
    description = "SignOn runtime with the Qt6 OAuth2 plugin and authentication UI";
    platforms = lib.platforms.linux;
  };
}
