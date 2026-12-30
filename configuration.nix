{
  config,
  lib,
  pkgs,
  inputs,
  modulesPath,
  ...
}:

let
  domain = "werewolf.simon-peleska.at";
  gitDomain = "git.simon-peleska.at";
  jellyfinDomain = "jellyfin.simon-peleska.at";
  # hermesDomain = "hermes.simon-peleska.at";
  # hermesPort = 9119;
  geburtstagDomain = "geburtstag.simon-peleska.at";
  geburtstagPort = 8090;
  weihnachtenDomain = "weihnachten.simon-peleska.at";
  willyDomain = "janosch.simon-peleska.at";
  willyPort = 8095;
  mosaicDomain = "mosaic.simon-peleska.at";
  mosaicHausDomain = "haus.mosaic.wien";
  mosaicInternDomain = "intern.haus.mosaic.wien";
  # The 3D house viewer. The viewer loads the build with the flats on any host
  # starting with "intern."; website/deploy.sh uploads the flat files only there.
  # Both hosts share one password, as the ?intern=1 flag did before.
  mosaicHausSite = root: {
    enableACME = true;
    forceSSL = true;
    inherit root;
    basicAuthFile = "/etc/nginx/mosaic.htpasswd";
    locations."/".tryFiles = "$uri $uri/ =404";
    # Vienna tiles are named by their content hash.
    locations."/assets/vienna/" = {
      tryFiles = "$uri =404";
      extraConfig = ''
        add_header Cache-Control "private, max-age=31536000, immutable" always;
      '';
    };
    extraConfig = ''
      add_header Cache-Control $mosaic_cache_control always;
    '';
  };
  mosaicWienDomain = "mosaic.wien";
  mosaicWienSite = {
    enableACME = true;
    forceSSL = true;
    root = "/srv/mosaic-wien";
    basicAuthFile = "/etc/nginx/mosaic-wien.htpasswd";
    locations."/".tryFiles = "$uri $uri/ =404";
    extraConfig = ''
      gzip_static on;
      add_header Cache-Control "no-cache" always;
    '';
  };
  calDomain = "cal.simon-peleska.at"; # the web app
  caldavDomain = "caldav.simon-peleska.at"; # CalDAV clients
  calPort = 5232;
  calSite = {
    enableACME = true;
    forceSSL = true;
    basicAuthFile = "/etc/nginx/caldav.htpasswd";

    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString calPort}";
      extraConfig = ''
        proxy_set_header X-Remote-User $remote_user;
      '';
    };
    # Clients probe these to find the server.
    locations."/.well-known/caldav".return = "301 /";
  };
  signalSocket = "/run/signal-cli/socket"; # see daily-check.nix
  bridgeHome = "/var/lib/protonbridge";

  # One-time Proton Mail login for caldav's email suggestions: sudo caldav-mail-login
  mailLogin = pkgs.writeShellApplication {
    name = "caldav-mail-login";
    runtimeInputs = with pkgs; [ coreutils util-linux gnupg pass protonmail-bridge config.systemd.package ];
    text = ''
      [ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
      as_bridge() { runuser -u protonbridge -- env HOME=${bridgeHome} PATH="$PATH" "$@"; }
      # Bridge encrypts its settings with a key it keeps in a keychain; on a
      # server that is `pass`, with a gpg key that has no passphrase.
      if [ ! -e ${bridgeHome}/.password-store/.gpg-id ]; then
        as_bridge gpg --batch --passphrase "" --quick-gen-key protonmail-bridge default default never
        as_bridge pass init protonmail-bridge
      fi
      # Only one Bridge may use the settings at a time.
      systemctl stop protonmail-bridge.service
      trap 'systemctl start protonmail-bridge.service' EXIT
      echo "In the Bridge shell: 'login' (Proton password and 2FA code), then 'info'"
      echo "shows the IMAP user name and password for caldav. Then 'exit'."
      as_bridge protonmail-bridge --cli
      trap - EXIT
      as_bridge gpgconf --kill gpg-agent
      systemctl start protonmail-bridge.service
      # An empty value would stop caldav from starting; quotes, backslashes and
      # spaces would be mangled by systemd's EnvironmentFile parsing.
      usable() {
        case "$1" in
        "" | *[[:space:]\"\'\\]*)
          echo "Empty, or contains a space, quote or backslash; try again."
          return 1
          ;;
        esac
      }
      while true; do
        read -rp "IMAP user name from 'info': " user
        usable "$user" && break
      done
      while true; do
        read -rsp "IMAP password from 'info' (not shown): " pass
        echo
        usable "$pass" && break
      done
      printf 'MAIL_IMAP=127.0.0.1:1143\nMAIL_USER=%s\nMAIL_PASSWORD=%s\n' "$user" "$pass" |
        install -D -m 600 /dev/stdin /etc/caldav/mail.env
      systemctl restart caldav.service
      echo "Done. The calendar page shows 'Email: connected since …' within a minute."
    '';
  };

  # Sylvies Geburtstagsseite — a small Go server; templates, CSS and images are
  # embedded in the binary, so there is no runtime state at all.
  geburtstagPkg = pkgs.buildGoModule {
    pname = "geburtstag";
    version = "1.0.0";
    src = ./geburtstag;
    vendorHash = null; # pure stdlib, no dependencies to vendor
  };
  sshPubKeys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwpQ60GkyiUQzKvQXwx+TEVrJ6Gtyr81OXkEshRm/SW"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHFqwByfThvVa8/np6/Ujrz0d6cb3RztwCbY78d25eRA simon@Framework"
  ];

  # Set this to the disk device shown in rescue mode (lsblk).
  # Typically /dev/sda on HDD/SSD servers, /dev/nvme0n1 on NVMe.
  disk = "/dev/sda";
in

{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
  ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

  # ── Disk layout (disko) ────────────────────────────────────────────────────
  # nixos-anywhere uses this to partition and format the disk automatically.
  # GPT + 1 MiB BIOS boot partition (required for GRUB on GPT) + ext4 root.
  # https://wiki.nixos.org/wiki/Install_NixOS_on_Hetzner_Cloud
  disko.devices.disk.main = {
    type = "disk";
    device = disk;
    content = {
      type = "gpt";
      partitions = {
        boot = {
          size = "1M";
          type = "EF02"; # BIOS boot partition — GRUB writes stage 1.5 here
          priority = 1; # must be first on disk
        };
        root = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };

  boot.loader.grub.enable = true; # device is set automatically by disko

  # ── Werewolf service ───────────────────────────────────────────────────────
  # API keys go in /etc/werewolf/secrets on the server (never committed).
  # Create it manually:
  #   echo "OPENAI_API_KEY=sk-..."   > /etc/werewolf/secrets
  #   echo "NARRATOR_API_KEY=sk-..." >> /etc/werewolf/secrets
  #   chown root:werewolf /etc/werewolf/secrets && chmod 640 /etc/werewolf/secrets
  services.werewolf = {
    enable = true;
    package = inputs.werewolf.packages.x86_64-linux.default;

    environmentFile = "/etc/werewolf/secrets";

    storyteller = true;
    storytellerLanguage = "de";
    storytellerTemperature = "1.5";
    storytellerMaxTokens = "1000";
    openaiModel = "openai/gpt-5.6-sol";
    openaiApiBase = "https://openrouter.ai/api/v1";

    narratorProvider = "openai-compatible";
    narratorVoice = "Algieba";
    narratorModel = "google/gemini-3.1-flash-tts-preview";
    # narratorProvider = "elevenlabs";
    # narratorVoice = "l4QW1L3S9K8vu4mB7I0i";
  };

  # # ── Hermes agent ───────────────────────────────────────────────────────────
  # # Secrets in /var/lib/hermes/env on the server (OPENROUTER_API_KEY).
  # services.hermes-agent = {
    # enable = true;
    # settings.model = {
      # default = "anthropic/claude-sonnet-5";
      # base_url = "https://openrouter.ai/api/v1";
    # };
    # environmentFiles = [ "/var/lib/hermes/env" ];
    # addToSystemPackages = true;
  # };

  # # Serve the web dashboard instead of the module's default `hermes gateway`
  # # (the Telegram/Discord bridge). Bound to loopback, so Hermes' own auth gate
  # # stays off and nginx's basic auth is the only thing guarding it.
  # systemd.services.hermes-agent.serviceConfig.ExecStart = lib.mkForce (
    # "${config.services.hermes-agent.package}/bin/hermes dashboard"
    # + " --no-open --port ${toString hermesPort}"
  # );

  # ── Gitea ──────────────────────────────────────────────────────────────────
  # Self-hosted git. Listens locally on HTTP_PORT; nginx terminates TLS and
  # reverse-proxies to it (see virtualHosts.${gitDomain} below).
  # DNS for ${gitDomain} must point at this server's IP before ACME can issue
  # a certificate for it.
  services.gitea = {
    enable = true;
    appName = "Simon's Gitea";
    database.type = "sqlite3";
    settings = {
      server = {
        ROOT_URL = "https://${gitDomain}/";
        HTTP_ADDR = "127.0.0.1";
        HTTP_PORT = 3000;
      };
      service = {
        DISABLE_REGISTRATION = true;
      };
    };
  };

  # ── Jellyfin media server ──────────────────────────────────────────────────
  # Media library, config and metadata live under /var/lib/jellyfin (persisted).
  # Drop media files somewhere like /srv/media and add libraries via the web UI
  # at https://jellyfin.simon-peleska.at on first run.
  services.jellyfin = {
    enable = true;
    openFirewall = false; # only reachable through the nginx reverse proxy
  };

  # ── Geburtstagsseite ───────────────────────────────────────────────────────
  # Stateless: everything is baked into the binary, the only "state" is a cookie
  # in the visitor's browser. Runs unprivileged behind the nginx reverse proxy.
  systemd.services.geburtstag = {
    description = "Sechs Geschenke — Geburtstagsseite";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];

    environment.ADDR = "127.0.0.1:${toString geburtstagPort}";

    serviceConfig = {
      ExecStart = "${geburtstagPkg}/bin/geschenke";
      Restart = "on-failure";
      DynamicUser = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  # ── CalDAV ─────────────────────────────────────────────────────────────────
  # Loopback only. nginx terminates TLS and does the basic auth, then passes the
  # user name in X-Remote-User, so the server has no passwords of its own and
  # every user only sees /<user>/. Events are plain files in /var/lib/caldav.
  #
  # Suggestions from messages: caldav reads simon's Signal messages from the
  # signal-cli daemon (daily-check.nix) and his email from Proton Mail Bridge
  # (below), and asks the Hetzner Inference API. The API token goes in a file
  # on the server (never committed); the unit doesn't start without it:
  #   sudo install -D -m 600 /dev/stdin /etc/caldav/inference-token   # paste, Ctrl-D
  # Email is off until `sudo caldav-mail-login` wrote /etc/caldav/mail.env.
  # Mailing work-hour appointments to the work address is off until
  # ./caldav-work-email.sh (on the laptop) copied it from Proton Pass into
  # /etc/caldav/work.env.
  systemd.services.caldav = {
    description = "CalDAV server";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" "signal-cli.service" "protonmail-bridge.service" ];

    environment = {
      ADDR = "127.0.0.1:${toString calPort}";
      DATA_DIR = "/var/lib/caldav";
      TURSO_GO_CACHE_DIR = "/tmp";
      TZ = "Europe/Vienna";
      MSG_USER = "simon";
      INFERENCE_TOKEN_FILE = "%d/inference-token";
      SIGNAL_SOCKET = signalSocket;
      SIGNAL_NOTIFY_GROUP = "Kalender"; # suggestions and alarms go there; 👍/👎 approves
      MAIL_SMTP = "127.0.0.1:1025"; # Bridge's SMTP, for the work invitations
    };

    serviceConfig = {
      ExecStart = "${inputs.caldav-server.packages.x86_64-linux.default}/bin/caldav";
      Restart = "on-failure";
      DynamicUser = true;
      LoadCredential = "inference-token:/etc/caldav/inference-token";
      EnvironmentFile = [
        "-/etc/caldav/mail.env" # MAIL_IMAP, MAIL_USER, MAIL_PASSWORD
        "-/etc/caldav/work.env" # WORK_EMAIL
      ];
      SupplementaryGroups = [ "signal" ]; # may use the signal-cli socket
      StateDirectory = "caldav";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      MemoryMax = "128M";
    };
  };

  # Proton Mail Bridge: decrypts simon's Proton Mail and serves it over IMAP
  # on 127.0.0.1:1143 (STARTTLS, self-signed) for caldav. It keeps a synced
  # copy of the mailbox in ${bridgeHome}. Starts once caldav-mail-login has
  # set up its keychain.
  users.users.protonbridge = {
    isSystemUser = true;
    group = "protonbridge";
    home = bridgeHome;
    createHome = true;
    homeMode = "700";
  };
  users.groups.protonbridge = { };
  systemd.services.protonmail-bridge = {
    description = "Proton Mail Bridge (IMAP for caldav)";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    unitConfig.ConditionPathExists = "${bridgeHome}/.password-store/.gpg-id";
    path = [ pkgs.pass pkgs.gnupg ];
    environment.HOME = bridgeHome;
    serviceConfig = {
      ExecStart = "${pkgs.protonmail-bridge}/bin/protonmail-bridge --noninteractive";
      User = "protonbridge";
      Group = "protonbridge";
      Restart = "always";
      RestartSec = 10;
      ProtectSystem = "strict";
      ReadWritePaths = [ bridgeHome ];
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  # ── Willy Werkel games ─────────────────────────────────────────────────────
  # The car and ship games (github.com/Simon-Peleska/schiffe_bauen, site/): a
  # static site plus a tiny Node server that keeps the saves in SQLite. The
  # site is built from the game CDs, so it isn't in the Nix store; site/upload
  # in that repo copies it to /srv/willy (dist/ and server.mjs) and restarts
  # the service. The saves live in /var/lib/willy.
  systemd.tmpfiles.rules = [
    "d /srv/willy 0755 admin users -"
    "d /srv/mosaic-haus 0755 admin users -"
    "d /srv/mosaic-intern 0755 admin users -"
    "d /srv/mosaic-wien 0755 admin users -"
    "d /srv/weihnachten 0755 admin users -"
  ];

  systemd.services.willy = {
    description = "Willy Werkel games";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    unitConfig.ConditionPathExists = "/srv/willy/server.mjs";

    serviceConfig = {
      ExecStart =
        "${pkgs.nodejs_22}/bin/node /srv/willy/server.mjs --dir /srv/willy/dist"
        + " --db /var/lib/willy/saves.sqlite --host 127.0.0.1 --port ${toString willyPort}";
      Restart = "on-failure";
      DynamicUser = true;
      StateDirectory = "willy";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  # ── nginx + HTTPS ──────────────────────────────────────────────────────────
  security.acme = {
    acceptTerms = true;
    # null = register without an email. "" breaks the renew safety check in 26.11
    # (it looks for a key file named ".key"), so every renewal failed.
    defaults.email = null;
  };

  services.nginx = {
    enable = true;
    recommendedProxySettings = true;
    recommendedTlsSettings = true;
    recommendedGzipSettings = true;

    # mosaic stamps every script/asset URL with ?v=<content hash>, so those can
    # be cached forever; index.html and unstamped JSON must still revalidate.
    appendHttpConfig = ''
      map $arg_v $mosaic_cache_control {
        "" "private, no-cache";
        default "private, max-age=31536000, immutable";
      }
    '';

    # Catch-all for requests that don't match any server_name below — i.e. scans
    # aimed at the bare IP or a spoofed Host header. Without this nginx falls
    # back to the first vhost and proxies that junk straight into the apps.
    # 444 closes the connection with no response; on 443 the TLS handshake is
    # refused outright, so no certificate is needed here.
    virtualHosts."_" = {
      default = true;
      rejectSSL = true;
      extraConfig = "return 444;";
    };

    virtualHosts.${domain} = {
      enableACME = true; # NixOS automatically renews via systemd timer
      forceSSL = true;

      locations."/" = {
        proxyPass = "http://${config.services.werewolf.listenAddr}";
        proxyWebsockets = true; # game uses persistent WebSocket connections
        extraConfig = ''
          proxy_read_timeout 3600s;
          proxy_send_timeout 3600s;
        '';
      };
    };

    virtualHosts.${gitDomain} = {
      enableACME = true;
      forceSSL = true;

      locations."/" = {
        proxyPass = "http://${config.services.gitea.settings.server.HTTP_ADDR}:${toString config.services.gitea.settings.server.HTTP_PORT}";
      };
    };

    # # Create the password file on the server (never committed):
    # #   nix-shell -p apacheHttpd --run 'htpasswd -c /etc/nginx/hermes.htpasswd simon'
    # #   chown nginx:nginx /etc/nginx/hermes.htpasswd && chmod 640 ...
    # virtualHosts.${hermesDomain} = {
      # enableACME = true;
      # forceSSL = true;
      # basicAuthFile = "/etc/nginx/hermes.htpasswd";

      # locations."/" = {
        # proxyPass = "http://127.0.0.1:${toString hermesPort}";
        # proxyWebsockets = true; # the dashboard talks JSON-RPC over WebSocket
        # extraConfig = ''
          # proxy_read_timeout 3600s;
          # proxy_send_timeout 3600s;
        # '';
      # };
    # };

    # Create the password file on the server (never committed):
    #   nix-shell -p apacheHttpd --run 'htpasswd -c /etc/nginx/janosch.htpasswd janosch'
    #   chown root:nginx /etc/nginx/janosch.htpasswd && chmod 640 ...
    virtualHosts.${willyDomain} = {
      enableACME = true;
      forceSSL = true;
      basicAuthFile = "/etc/nginx/janosch.htpasswd";

      # the games send all their saves in one request
      extraConfig = ''
        client_max_body_size 60M;
      '';

      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString willyPort}";
      };
    };

    virtualHosts.${mosaicHausDomain} = mosaicHausSite "/srv/mosaic-haus";
    virtualHosts.${mosaicInternDomain} = mosaicHausSite "/srv/mosaic-intern";
    # The viewer's old address; old links keep working.
    virtualHosts.${mosaicDomain} = {
      enableACME = true;
      forceSSL = true;
      globalRedirect = mosaicHausDomain;
      # Old links to the flats used ?intern=1.
      extraConfig = ''
        if ($arg_intern = 1) { return 301 https://${mosaicInternDomain}$request_uri; }
      '';
    };

    # Static site uploaded to /srv/mosaic-wien (not content-hash stamped, so it
    # revalidates on every load). Create the password file on the server (never
    # committed):
    #   nix-shell -p apacheHttpd --run 'htpasswd -B -c /etc/nginx/mosaic-wien.htpasswd mosaic'
    #   chown root:nginx /etc/nginx/mosaic-wien.htpasswd && chmod 640 ...
    virtualHosts.${mosaicWienDomain} = mosaicWienSite;
    # Plain alias with its own cert for now; was a redirect to the bare domain.
    virtualHosts."www.${mosaicWienDomain}" = mosaicWienSite;

    # Create the password file on the server (never committed). The basic-auth
    # user name is the CalDAV user; point calendar apps at https://${caldavDomain}/
    # and the browser at https://${calDomain}/. Both reach the same server, which
    # tells the web app and CalDAV apart by path, so calendar apps set up on
    # ${calDomain} before keep working.
    #   nix-shell -p apacheHttpd --run 'htpasswd -B -c /etc/nginx/caldav.htpasswd simon'
    #   chown root:nginx /etc/nginx/caldav.htpasswd && chmod 640 ...
    virtualHosts.${calDomain} = calSite;
    virtualHosts.${caldavDomain} = calSite;

    virtualHosts.${geburtstagDomain} = {
      enableACME = true;
      forceSSL = true;

      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString geburtstagPort}";
      };
    };

    # Static Christmas page, uploaded to /srv/weihnachten by deploy.sh in the
    # weihnachten repo (kept out of git here because it is personal).
    virtualHosts.${weihnachtenDomain} = {
      enableACME = true;
      forceSSL = true;
      root = "/srv/weihnachten";
      locations."/".tryFiles = "$uri $uri/ =404";
      extraConfig = ''
        add_header Cache-Control "no-cache" always;
      '';
    };

    virtualHosts.${jellyfinDomain} = {
      enableACME = true;
      forceSSL = true;

      # Allow large uploads (e.g. when syncing/transcoding); off-by-default in nginx.
      extraConfig = ''
        client_max_body_size 20M;
      '';

      locations."/" = {
        proxyPass = "http://127.0.0.1:8096"; # Jellyfin's default HTTP port
        proxyWebsockets = true; # required for the web client's live updates
        extraConfig = ''
          proxy_buffering off; # better streaming behaviour
        '';
      };
    };
  };

  networking.firewall.allowedTCPPorts = [
    80
    443
  ];

  # ── fail2ban ───────────────────────────────────────────────────────────────
  # Bans repeat offenders at the firewall, so a scanner that keeps probing stops
  # costing nginx anything.
  #
  # The workhorse is nginx-scan-flood below: it counts 404s and 444s per IP
  # regardless of what was asked for, so there is no probe-path list to maintain.
  # Measured against a day of real traffic, legitimate visitors produced at most
  # ~5 404s (alongside plenty of 200s) while scanners produced 22–271 with almost
  # no 200s, so 20 in 10 minutes sits well clear of both.
  services.fail2ban = {
    enable = true;
    maxretry = 5;
    bantime = "1h";
    # Each repeat ban lasts longer than the last, up to a week.
    bantime-increment = {
      enable = true;
      maxtime = "168h";
    };
    jails = {
      # Any IP racking up 404s or 444s fast, whatever it is probing for. Higher
      # maxretry than the global default because a single scan run trips it many
      # times over, while a real visitor never gets close: 20 in 10 minutes is
      # far above a stray hit on the bare IP but far below any real scan.
      nginx-scan-flood.settings = {
        enabled = true;
        filter = "nginx-scan-flood";
        logpath = "/var/log/nginx/access.log";
        backend = "auto";
        maxretry = 20;
        findtime = 600;
      };
      # Kept alongside the above: it catches the wp-login/phpMyAdmin crowd on the
      # global 5-strike threshold, well before they reach 20 404s.
      nginx-botsearch.settings = {
        enabled = true;
        logpath = "/var/log/nginx/access.log";
        backend = "auto";
      };
      # Malformed requests — usually port/protocol scanners speaking the wrong
      # protocol at an HTTPS port.
      nginx-bad-request.settings = {
        enabled = true;
        logpath = "/var/log/nginx/access.log";
        backend = "auto";
      };
      # Brute force against the basic auth on ${willyDomain}, ${mosaicHausDomain}, ${mosaicInternDomain} and ${mosaicWienDomain}.
      nginx-http-auth.settings = {
        enabled = true;
        logpath = "/var/log/nginx/error.log";
        backend = "auto";
      };
    };
  };

  # Matches 404s (path not found) and 444s (the catch-all vhost above dropping a
  # request whose Host header matched no site), keyed on the client IP.
  # Deliberately path-agnostic — the jail's rate threshold does the work, so this
  # never needs updating as scanners change what they probe for. The empty [] is
  # how fail2ban filters spell "the timestamp datepattern consumed this".
  environment.etc."fail2ban/filter.d/nginx-scan-flood.conf".text = ''
    [Definition]
    failregex = ^<HOST> - \S+ \[\] "[^"]*" (?:404|444)\s
    ignoreregex =
    datepattern = {^LN-BEG}%%ExY(?P<_sep>[-/.])%%m(?P=_sep)%%d[T ]%%H:%%M:%%S(?:[.,]%%f)?(?:\s*%%z)?
                  ^[^\[]*\[({DATE})
                  {^LN-BEG}
  '';

  # ── Automatic OS updates ───────────────────────────────────────────────────
  # Pulls the latest commit from this flake's GitHub repo and switches to it.
  # The werewolf version is pinned via flake.lock — run `nix flake update werewolf`
  # in this repo and push to deploy a new game version.
  # system.autoUpgrade = {
  #   enable = true;
  #   flake = "github:simon-peleska/server";
  #   dates = "04:00"; # daily at 4 AM
  #   randomizedDelaySec = "1h"; # spread load if you run multiple servers
  #   allowReboot = true; # reboot automatically after kernel upgrades
  # };

  # ── Nix daemon ────────────────────────────────────────────────────────────
  # Allow admin to push unsigned store paths (needed for remote build via laptop).
  nix.settings.trusted-users = [ "root" "admin" ];

  # ── Machine basics ─────────────────────────────────────────────────────────
  networking.hostName = "server-1";

  # ── Static networking (Hetzner Cloud) ─────────────────────────────────────
  # IPv4 is /32 on Hetzner — the gateway 172.31.1.1 is not in the same subnet,
  # so GatewayOnLink = true is required.
  # https://wiki.nixos.org/wiki/Install_NixOS_on_Hetzner_Cloud
  networking.useNetworkd = true;
  systemd.network.enable = true;
  systemd.network.networks."30-wan" = {
    matchConfig.Name = "ens3"; # ens3 on amd64; enp1s0 on arm64 — verify with `ip addr`
    networkConfig.DHCP = "no";
    address = [
      "178.104.5.193/32"
      "2a01:4f8:1c19:1d5a::1/64"
    ];
    routes = [
      {
        Gateway = "172.31.1.1";
        GatewayOnLink = true;
      }
      { Gateway = "fe80::1"; }
    ];
  };

  environment.systemPackages = [ pkgs.neovim mailLogin ];

  time.timeZone = "UTC";

  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
    settings.PermitRootLogin = "no";
  };

  users.users.admin = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = sshPubKeys;
  };

  # Allow `admin` to run sudo without a password (optional — remove if you prefer typed sudo).
  security.sudo.wheelNeedsPassword = false;

  system.stateVersion = "26.05";
}
