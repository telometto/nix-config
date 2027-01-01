{
  config,
  consts,
  inputs,
  jellyfinSettings,
  lib,
  pkgs,
  VARS,
  ...
}:
let
  private = inputs.nix-secrets;
  inherit (config.sys.virtualisation) microvm;
  inherit (config.sys.services) glance grafana;
  inherit (config.services.glance.settings) server pages;
  authenticated = private.secrets ? glanceFile;
  backendPort = consts.ports.host.glance;
  unprivilegedStart = config.boot.kernel.sysctl."net.ipv4.ip_unprivileged_port_start" or 1024;
  # Loopback HTTP cannot authenticate the Grafana listener after a restart.
  # Ignore stale selections before requesting any credentials from SOPS.
  integrations = builtins.filter (name: name != "grafana") (private.glanceIntegrations or [ ]);
  registry = import ../../../vms/vm-registry.nix { inherit consts; };
  inherit (import ../../../vms/microvm-network-defaults.nix) sharedBridge;
  bridgeEntries = lib.concatMapStringsSep "\n" (
    vm: "${builtins.toJSON vm.ip}: ${builtins.toJSON (vm.hostBridge or sharedBridge.name)},"
  );
  prometheusUrl =
    let
      inherit (config.services) prometheus;
      octet = "([0-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-5])";
      address = prometheus.listenAddress;
      # Prometheus defaults its internal routes to the external URL's path.
      # NixOS also accepts --web.route-prefix=/path and --web.route-prefix /path.
      flags = " " + lib.concatStringsSep " " prometheus.extraFlags;
      webFlag =
        name: fallback:
        let
          match = builtins.match ".*[[:space:]]--web[.]${name}(=|[[:space:]]+)([^[:space:]]+).*" flags;
        in
        if match == null then fallback else builtins.elemAt match 1;
      external = webFlag "external-url" (toString prometheus.webExternalUrl);
      # Discard the external authority, query and fragment.
      path = builtins.elemAt (builtins.match "([^/?#]+:)?(//[^/?#]*)?([^?#]*).*" external) 2;
      route = webFlag "route-prefix" path;
      prefix = lib.removeSuffix "/" (lib.strings.normalizePath "/${route}");
    in
    if address == "[::1]" || builtins.match "127([.]${octet}){3}" address != null then
      "http://${address}:${toString prometheus.port}${prefix}"
    else
      throw "Glance requires a loopback Prometheus listenAddress (127.0.0.0/8 or [::1])";
  dashboard = import ../../../lib/glance {
    inherit
      lib
      consts
      prometheusUrl
      integrations
      jellyfinSettings
      ;
    jellyfinDomain = VARS.domains.public;
    grafana =
      if
        config.services.grafana.enable
        && config.services.traefik.dynamicConfigOptions ? http.routers.grafana
      then
        "https://${grafana.reverseProxy.domain}"
        + lib.removeSuffix "/" (lib.strings.normalizePath "/${toString grafana.subPath}")
      else
        null;
    inherit (config.sys.services.electricityPriceExporter) priceArea;
    inherit (microvm.publication) canonicalDomain;
    instances = lib.optionalAttrs microvm.enable microvm.instances;
    inherit (config.sys.secrets) glanceFiles;
  };

  # Glance embeds pageData in the login page and each page shell. Allow only
  # these scripts. The rendering test checks the exact whitespace on upgrades.
  traefik = import ../../../lib/traefik.nix { inherit lib; };
  scriptHash =
    slug:
    let
      pageField = lib.optionalString (slug != "") ''slug: "${slug}", '';
      script = lib.concatStringsSep "\n" [
        ""
        "    if (navigator.platform === 'iPhone') document.documentElement.classList.add('ios');"
        "    const pageData = {"
        "         ${pageField}"
        "        baseURL: \"\","
        "        theme: \"default\","
        "    };"
        "    "
      ];
      hash = builtins.convertHash {
        hashAlgo = "sha256";
        hash = builtins.hashString "sha256" script;
        toHashFormat = "base64";
      };
    in
    "'sha256-${hash}'";
  slugs = if authenticated then [ "" ] ++ map (page: page.slug) pages else [ "calendar" ];
  csp =
    lib.replaceStrings
      [ "script-src 'self'" "style-src 'self'" ]
      [
        "script-src 'self' ${lib.concatMapStringsSep " " scriptHash slugs}"
        "style-src 'self' 'unsafe-inline'"
      ]
      traefik.defaultCsp;
in
{
  # Browsers can still send dashboard cookies and login forms after rollback.
  # Protect the shared backend even when Glance serves only the calendar.
  config = lib.mkIf glance.enable (
    lib.mkMerge [
      {
        sys.services.glance = {
          # The theme name is embedded in pageData and must match scriptHash.
          settings =
            lib.recursiveUpdate (if authenticated then dashboard.settings else { theme.disable-picker = true; })
              {
                # Local clients can reach loopback directly. Never trust their X-Forwarded-For.
                server.proxied = false;
              };
          reverseProxy.middlewares = [ "glance-headers" ];
        };
        services.traefik.dynamic.files.glance-headers.settings.http.middlewares.glance-headers =
          traefik.mkSecurityHeaders
            { inherit csp; };
        assertions = [
          {
            assertion =
              glance.host == "127.0.0.1"
              && glance.port == backendPort
              && server.host == glance.host
              && server.port == glance.port
              && backendPort < lib.toInt (toString unprivilegedStart);
            message = "Glance requires a privileged IPv4 loopback listener.";
          }
        ];
        systemd.services.glance.serviceConfig = {
          # The host network namespace requires the bind capability in the
          # host user namespace. Limit the dynamic user to this one TCP port.
          PrivateUsers = lib.mkForce false;
          AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          SocketBindAllow = "ipv4:tcp:${toString backendPort}";
          SocketBindDeny = "any";
        };
      }
      (lib.mkIf authenticated {
        services.glance.package = pkgs.glance.overrideAttrs (old: {
          postPatch = (old.postPatch or "") + ''
            # Direct local clients can use different loopback addresses. Keep
            # only the TCP peer in failure logs and share one counter with Traefik.
            # Replace expired entries on lookup. A second expiry check during
            # cleanup could discard the first attempt of the new window.
            patch -p1 --fuzz=0 --ignore-whitespace <<'PATCH'
            --- a/internal/glance/auth.go
            +++ b/internal/glance/auth.go
            @@ -144,18 +144,20 @@
                 a.authAttemptsMu.Lock()
            +    const loginKey = "dashboard"
                 exceededRateLimit, retryAfter := func() (bool, int) {
            -        attempt, exists := a.failedAuthAttempts[ip]
            -        if !exists {
            -            a.failedAuthAttempts[ip] = &failedAuthAttempt{
            +        now := time.Now()
            +        attempt := a.failedAuthAttempts[loginKey]
            +        if attempt == nil || now.Sub(attempt.first) >= AUTH_RATE_LIMIT_WINDOW {
            +            a.failedAuthAttempts[loginKey] = &failedAuthAttempt{
                             attempts: 1,
            -                first:    time.Now(),
            +                first:    now,
                         }

                         return false, 0
                     }

            -        elapsed := time.Since(attempt.first)
            -        if elapsed < AUTH_RATE_LIMIT_WINDOW && attempt.attempts >= AUTH_RATE_LIMIT_MAX_ATTEMPTS {
            -            return true, max(1, int(AUTH_RATE_LIMIT_WINDOW.Seconds()-elapsed.Seconds()))
            +        if attempt.attempts >= AUTH_RATE_LIMIT_MAX_ATTEMPTS {
            +            remaining := AUTH_RATE_LIMIT_WINDOW - now.Sub(attempt.first)
            +            return true, int((remaining + time.Second - 1) / time.Second)
                     }

                     attempt.attempts++
            @@ -171,9 +173,3 @@
                 } else {
            -        // Clean up old failed attempts
            -        for ipOfAttempt := range a.failedAuthAttempts {
            -            if time.Since(a.failedAuthAttempts[ipOfAttempt].first) > AUTH_RATE_LIMIT_WINDOW {
            -                delete(a.failedAuthAttempts, ipOfAttempt)
            -            }
            -        }
                     a.authAttemptsMu.Unlock()
                 }
            @@ -198,6 +194,3 @@
                 logAuthFailure := func() {
            -        log.Printf(
            -            "Failed login attempt for user '%s' from %s",
            -            creds.Username, ip,
            -        )
            +        log.Printf("Failed login attempt from %s", ip)
                 }
            @@ -243,3 +236,3 @@
                 a.authAttemptsMu.Lock()
            -    delete(a.failedAuthAttempts, ip)
            +    delete(a.failedAuthAttempts, loginKey)
                 a.authAttemptsMu.Unlock()
            PATCH

            # Bind before connect so a route change cannot send guest requests
            # over another interface. Cover both shared widget transports.
            cat > internal/glance/guest_routes_linux.go <<'GO'
            package glance

            import (
                "net"
                "syscall"
            )

            var guestBridges = map[string]string{
                ${bridgeEntries (builtins.attrValues registry)}
            }

            func bindGuestBridge(_ string, address string, conn syscall.RawConn) error {
                host, _, err := net.SplitHostPort(address)
                if err != nil {
                    return err
                }
                bridge, isGuest := guestBridges[host]
                if !isGuest {
                    return nil
                }
                var bindErr error
                if err := conn.Control(func(fd uintptr) {
                    bindErr = syscall.BindToDevice(int(fd), bridge)
                }); err != nil {
                    return err
                }
                return bindErr
            }

            var widgetDialer = net.Dialer{Control: bindGuestBridge}
            GO
            # A custom dialer disables automatic HTTP/2. Preserve it on the
            # default client only. The insecure client already uses custom TLS.
            substituteInPlace internal/glance/widget-utils.go \
              --replace-fail 'MaxIdleConnsPerHost: 10,' \
                'MaxIdleConnsPerHost: 10, DialContext: widgetDialer.DialContext, ForceAttemptHTTP2: true,' \
              --replace-fail 'TLSClientConfig: &tls.Config{' \
                'DialContext: widgetDialer.DialContext, TLSClientConfig: &tls.Config{'

            # A blank success response is not an empty inbox or a zero count.
            # A malformed response can still contain private data.
            # Keep the generic error that the template caller already logs.
            patch -p1 --fuzz=0 --ignore-whitespace <<'PATCH'
            --- a/internal/glance/widget-custom-api.go
            +++ b/internal/glance/widget-custom-api.go
            @@ -265,10 +265,4 @@
            -    if !req.SkipJSONValidation && body != "" && !gjson.Valid(body) {
            +    if !req.SkipJSONValidation && !gjson.Valid(body) {
                     if 200 <= resp.StatusCode && resp.StatusCode < 300 {
            -            truncatedBody, isTruncated := limitStringLength(body, 100)
            -            if isTruncated {
            -                truncatedBody += "... <truncated>"
            -            }
            -
            -            slog.Error("Invalid response JSON in custom API widget", "url", req.httpRequest.URL.String(), "body", truncatedBody)
                         return nil, errors.New("invalid response JSON")
                     }
            PATCH

            # Stop before Go can forward an API key or replay the SABnzbd form.
            # Leave the shared redirect policy used by feeds untouched.
            substituteInPlace internal/glance/widget-custom-api.go \
              --replace-fail 'resp, err := client.Do(req.httpRequest.WithContext(ctx))' \
                'direct := *client
                 direct.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
                 resp, err := direct.Do(req.httpRequest.WithContext(ctx))'
          '';
          preCheck = (old.preCheck or "") + ''
            cat > internal/glance/dashboard_login_test.go <<'GO'
            package glance

            import (
                "fmt"
                "log"
                "net/http"
                "net/http/httptest"
                "strings"
                "testing"
                "testing/synctest"
                "time"
            )

            func TestDashboardLoginLimit(t *testing.T) {
                // Advance the randomized failure delays on a virtual clock.
                synctest.Test(t, testDashboardLoginLimit)
            }

            func testDashboardLoginLimit(t *testing.T) {
                cfg := config{Pages: []page{{Title: "Home"}}}
                key, err := makeAuthSecretKey(AUTH_SECRET_KEY_LENGTH)
                if err != nil {
                    t.Fatal(err)
                }
                cfg.Auth.SecretKey = key
                cfg.Auth.Users = map[string]*user{"admin": {Password: "synthetic"}}
                app, err := newApplication(&cfg)
                if err != nil {
                    t.Fatal(err)
                }

                loginAs := func(peer, username, password string, want int) string {
                    t.Helper()
                    body := fmt.Sprintf(`{"username":%q,"password":%q}`, username, password)
                    req := httptest.NewRequest(http.MethodPost, "/api/authenticate", strings.NewReader(body))
                    req.RemoteAddr = peer + ":12345"
                    req.Header.Set("Content-Type", "application/json")
                    req.Header.Set("X-Forwarded-For", "192.0.2." + strings.TrimPrefix(peer, "127.0.0."))
                    req.Header.Set("X-Forwarded-Proto", "https")
                    resp := httptest.NewRecorder()
                    app.handleAuthenticationAttempt(resp, req)
                    if resp.Code != want {
                        t.Fatalf("login from %s returned %d, want %d", peer, resp.Code, want)
                    }
                    retry := resp.Header().Get("Retry-After")
                    if want == http.StatusTooManyRequests && retry == "" {
                        t.Fatal("missing Retry-After")
                    }
                    return retry
                }

                // Even a rejected multiline name must produce only one peer-only record.
                func() {
                    var record strings.Builder
                    defer log.SetOutput(log.Writer())
                    defer log.SetFlags(log.Flags())
                    log.SetOutput(&record)
                    log.SetFlags(0)
                    loginAs("127.0.0.2", "invalid\n"+strings.Repeat("x", 4096), "wrong", http.StatusUnauthorized)
                    if record.String() != "Failed login attempt from 127.0.0.2\n" {
                        t.Fatalf("expected one login failure with only the TCP peer, got %d bytes", record.Len())
                    }
                }()
                login := func(peer, password string, want int) string {
                    t.Helper()
                    return loginAs(peer, "admin", password, want)
                }
                login("127.0.0.1", "synthetic", http.StatusOK)
                for _, remaining := range []time.Duration{2 * time.Second, 1900 * time.Millisecond} {
                    start := time.Now()
                    for i := 2; i <= 6; i++ {
                        login(fmt.Sprintf("127.0.0.%d", i), "wrong", http.StatusUnauthorized)
                    }
                    login("127.0.0.7", "wrong", http.StatusTooManyRequests)
                    // Account for the random delays before the blocked request arrives.
                    time.Sleep(5*time.Minute - remaining - time.Since(start))
                    retry := login("127.0.0.1", "synthetic", http.StatusTooManyRequests)
                    if retry != "2" {
                        t.Fatalf("with %s left, got Retry-After %q, want 2", remaining, retry)
                    }
                    time.Sleep(2 * time.Second)
                }
                login("127.0.0.1", "synthetic", http.StatusOK)
            }
            GO
            # The dashboard fixtures use a loopback HTTP proxy. Exercise direct
            # connections too, without requiring any bridges in the build sandbox.
            cat > internal/glance/guest_routes_linux_test.go <<'GO'
            package glance

            import (
                "errors"
                "net/http"
                "net/http/httptest"
                "syscall"
                "testing"
            )

            func checkBridges(t *testing.T, bridges, want map[string]string) {
                t.Helper()
                if len(bridges) != len(want) {
                    t.Errorf("guestBridges has %d entries, want %d", len(bridges), len(want))
                }
                for ip, bridge := range want {
                    if got := bridges[ip]; got != bridge {
                        t.Errorf("guestBridges[%q] = %q, want %q", ip, got, bridge)
                    }
                }
            }

            func TestRegisteredGuestBridges(t *testing.T) {
                // Check the actual dialer's map independently of bridgeEntries.
                checkBridges(t, guestBridges, map[string]string{
                    ${lib.concatMapAttrsStringSep "\n" (
                      _: vm: "${builtins.toJSON vm.ip}: ${builtins.toJSON (vm.hostBridge or sharedBridge.name)},"
                    ) registry}
                })
            }

            func TestGuestBridges(t *testing.T) {
                bridges := map[string]string{
                    ${bridgeEntries [
                      { ip = "192.0.2.1"; }
                      {
                        ip = "192.0.2.2";
                        hostBridge = "test-br0";
                      }
                    ]}
                }
                checkBridges(t, bridges, map[string]string{
                    "192.0.2.1": ${builtins.toJSON sharedBridge.name},
                    "192.0.2.2": "test-br0",
                })
            }

            func TestMissingGuestBridge(t *testing.T) {
                alternate := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
                    t.Error("guest request reached the alternate listener")
                }))
                defer alternate.Close()
                guestBridges["127.0.0.1"] = "missing-br0"
                defer delete(guestBridges, "127.0.0.1")
                for _, client := range []*http.Client{defaultHTTPClient, defaultInsecureHTTPClient} {
                    resp, err := client.Get(alternate.URL)
                    if resp != nil {
                        resp.Body.Close()
                    }
                    if !errors.Is(err, syscall.ENODEV) {
                        t.Errorf("expected a missing bridge error, got %v", err)
                    }
                }
                for _, insecure := range []bool{false, true} {
                    req := &CustomAPIRequest{URL: alternate.URL, AllowInsecure: insecure}
                    if err := req.initialize(); err != nil {
                        t.Fatal(err)
                    }
                    if _, err := fetchCustomAPIResponse(t.Context(), req); !errors.Is(err, syscall.ENODEV) {
                        t.Errorf("custom API AllowInsecure=%t: expected a missing bridge error, got %v", insecure, err)
                    }
                }
            }
            GO
          '';
        });
        # ExecStartPre must read the new generation even on a rotation-triggered restart.
        systemd.services.glance = {
          after = [ "sops-install-secrets.service" ];
          requires = [ "sops-install-secrets.service" ];
          # Keep authenticated guest requests off HTTP proxies.
          serviceConfig.UnsetEnvironment = [
            "HTTP_PROXY"
            "http_proxy"
          ];
        };
        sys.services.glance.secretNames = dashboard.secretNames;
      })
    ]
  );
}
