# services.houdini: login server, world servers, their Postgres and Redis, and
# optionally the AS3 ("vanilla") web client and dash served by nginx.
{
  wand,
  dashSrc,
  snowflakeSrc,
  vanilla-media,
}: {
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.houdini;
  inherit (lib) mkOption mkEnableOption mkIf types;

  # No host in the URL: gino drops query parameters, and asyncpg then falls
  # back to PGHOST, which points at the socket directory.
  dbUrl = "postgresql://${cfg.database.user}@/${cfg.database.name}";

  commonArgs =
    [
      "--database-url"
      dbUrl
      "--redis-address"
      cfg.redis.address
      "--redis-port"
      (toString cfg.redis.port)
      "--timezone"
      cfg.timezone
      "--default-client"
      cfg.defaultClient
      "--address"
      cfg.listenAddress
    ]
    ++ lib.optional cfg.expireMembership "--expire-membership"
    ++ lib.optional cfg.autoBuddies "--auto-buddies"
    ++ lib.optional cfg.reusableCodes "--reusable-codes"
    ++ lib.optionals (cfg.clientYearsBack != 0) ["--client-years-back" (toString cfg.clientYearsBack)]
    ++ ["--payouts" "${payoutsFile}"]
    ++ lib.optionals (cfg.party.start != null) ["--party-start" cfg.party.start "--party-days" (toString cfg.party.days)]
    ++ cfg.extraArgs;

  serverUnit = description: args: {
    inherit description;
    wantedBy = ["multi-user.target"];
    after = ["network.target" "houdini-db-init.service"] ++ lib.optional cfg.redis.createLocally "redis-houdini.service";
    requires = ["houdini-db-init.service"] ++ lib.optional cfg.redis.createLocally "redis-houdini.service";

    environment.PGHOST = cfg.database.socketDir;

    serviceConfig = {
      ExecStart = lib.escapeShellArgs ([(lib.getExe cfg.package)] ++ args ++ commonArgs);
      User = cfg.user;
      Group = cfg.group;
      StateDirectory = "houdini";
      WorkingDirectory = "/var/lib/houdini";
      Restart = "on-failure";
      RestartSec = 5;

      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectControlGroups = true;
      RestrictSUIDSGID = true;
    };
  };

  worldOpts = {name, ...}: {
    options = {
      id = mkOption {
        type = types.int;
        description = "Server id the client lists in servers.xml.";
      };
      displayName = mkOption {
        type = types.str;
        default = lib.toUpper (lib.substring 0 1 name) + lib.substring 1 (-1) name;
        description = "Name shown on the server select screen.";
      };
      port = mkOption {type = types.port;};
      lang = mkOption {
        type = types.enum ["en" "es" "pt" "fr" "de" "ru"];
        default = "en";
      };
      capacity = mkOption {
        type = types.int;
        default = 200;
      };
    };
  };

  # The AS3 client reads its world list from here, not from the login server.
  serversXml = pkgs.writeText "servers.xml" ''
    <?xml version="1.0" encoding="UTF-8"?>
    <servers>
       <environment name="live">
          <login address="${cfg.publicAddress}" port="${toString cfg.login.port}" />
          <redemption address="${cfg.publicAddress}" port="${toString (lib.head (lib.attrValues cfg.worlds)).port}" />
    ${lib.concatStrings (lib.mapAttrsToList (_: w: ''
        <language locale="${w.lang}">
           <server id="${toString w.id}" name="${w.displayName}" safe="false" address="${cfg.publicAddress}" port="${toString w.port}" />
        </language>
      '')
      cfg.worlds)}   </environment>
    </servers>
  '';

  inherit (cfg) web;
  # With publicUrl everything shares one origin, media under /media: behind an
  # SSO proxy a second origin would be fetched without the session cookie.
  singleOrigin = web.publicUrl != null;
  playUrl =
    if singleOrigin
    then lib.removeSuffix "/" web.publicUrl
    else "http://${cfg.publicAddress}:${toString web.playPort}";
  mediaUrl =
    if singleOrigin
    then "${playUrl}/media"
    else "http://${cfg.publicAddress}:${toString web.mediaPort}";
  wsUrl = lib.replaceStrings ["https://" "http://"] ["wss://" "ws://"] playUrl;
  playHost = lib.head (lib.splitString "/" (lib.removePrefix "https://" (lib.removePrefix "http://" playUrl)));

  listenOn = port: map (addr: {inherit addr port;}) web.listenAddresses;

  # Store files are all dated 1970, which browsers take as "never changes" and
  # stop asking; a swapped SWF then only shows after a cache wipe. A location's
  # add_header drops the server's, so the CORS one is repeated here.
  revalidate = "add_header Cache-Control no-cache always; ${lib.optionalString ruffle.enable "add_header Access-Control-Allow-Origin * always;"}";

  # The media vhost's locations, mounted at / on its own port or at /media on
  # the play vhost.
  mediaLocations = prefix:
    {
      "= ${prefix}/play/web_service/environment_data.xml".alias = environmentData;
      "= ${prefix}/play/servers.xml".alias = serversXml;
      "= ${prefix}/crossdomain.xml".alias = crossdomain;
      "= ${prefix}/play/web_service/payouts.json" = {
        alias = payoutsFile;
        extraConfig = revalidate;
      };
    }
    // lib.optionalAttrs (prefix != "" && web.overlayDir == null) {
      "${prefix}/" = {
        alias = "${web.mediaDir}/media/";
        extraConfig = revalidate;
      };
    }
    # A file in the overlay shadows the pinned media; anything else falls
    # through to it by an internal redirect, since try_files cannot alias.
    // lib.optionalAttrs (prefix != "" && web.overlayDir != null) {
      "${prefix}/" = {
        root = web.overlayDir;
        tryFiles = "$uri /stock-media$uri";
        extraConfig = revalidate;
      };
      "/stock-media${prefix}/" = {
        alias = "${web.mediaDir}/media/";
        extraConfig = "internal; ${revalidate}";
      };
    }
    // lib.optionalAttrs cfg.dash.enable {
      "${prefix}/social/autocomplete/v2/search/suggestions" = toDash "/autocomplete";
    };

  # Ruffle can't open TCP sockets from a browser, so each game socket gets a
  # websockify bridge on loopback, reached through the play vhost at /ws/<name>.
  inherit (web) ruffle;
  bridges =
    {login = cfg.login.port;}
    // lib.mapAttrs (_: w: w.port) cfg.worlds
    // lib.optionalAttrs cfg.snow.enable {snow = cfg.snow.port;};
  bridgePort = port: port + ruffle.bridgePortOffset;
  # global_crumbs.swf hardcodes the login server as 127.0.0.1 and sometimes
  # wins over servers.xml, so that host is mapped to the same bridges too.
  rufflePlayer = builtins.toJSON {
    socketProxy = lib.concatMap (host:
      lib.mapAttrsToList (name: port: {
        inherit host port;
        proxyUrl = "${wsUrl}/ws/${name}";
      })
      bridges) (lib.unique [cfg.publicAddress "127.0.0.1"]);
    autoplay = "on";
    unmuteOverlay = "hidden";
  };
  # Only the world sockets: login closes on purpose after each sign-in, and
  # Card-Jitsu Snow's when a match ends.
  worldSockets = builtins.toJSON (map (name: "/ws/${name}") (lib.attrNames cfg.worlds));
  ruffleTags = ''
    <script>window.HOUDINI_WORLD_SOCKETS = ${worldSockets};</script>
    <script>${builtins.readFile ./reconnect.js}</script>
    <script>window.RufflePlayer = window.RufflePlayer || {}; window.RufflePlayer.config = ${rufflePlayer};</script>
    <script src="/ruffle/ruffle.js"></script>
  '';

  # wand's templates are dockerize/Go templates; these are the only fields the
  # vanilla ones use.
  # Plain string work on the templates, so evaluation never has to build anything.
  renderText = path:
    lib.replaceStrings
    ["{{ .Env.WEB_VANILLA_MEDIA }}" "{{ .Env.WEB_VANILLA_PLAY }}" "{{ (parseUrl .Env.WEB_VANILLA_PLAY).Host }}"]
    [mediaUrl playUrl playHost]
    (builtins.readFile path);
  render = name: path: pkgs.writeText name (renderText path);

  # The page's menus link to Disney's Club Penguin sites, which no longer
  # exist; both spellings (plain and JSON-escaped) are pointed at this one.
  ownLinks = let
    host = ''(www\.|secured\.|play\.)?clubpenguin(island)?\.com'';
  in
    pkgs.writeText "own-links.sed" ''
      s#https?:\\/\\/${host}(\\/[A-Za-z0-9_.?=&-]*)*#${lib.replaceStrings ["/"] [''\\/''] playUrl}\\/#g
      s#https?://${host}[^"'< ]*#${playUrl}/#g
    '';

  tpl = "${wand}/templates/vanilla-media";
  playIndex = lang: let
    page = renderText "${tpl}/play/${lib.optionalString (lang != "en") "${lang}/"}index.html.template";
    withRuffle =
      if ruffle.enable
      then lib.replaceStrings ["</head>"] ["${ruffleTags}</head>"] page
      else page;
  in
    pkgs.runCommand "index-${lang}.html" {
      text = withRuffle;
      passAsFile = ["text"];
    } ''sed -E -f ${ownLinks} "$textPath" > $out'';
  # One table for what Houdini pays and what the play page's entry screen shows.
  payoutsFile = pkgs.writeText "payouts.json" (builtins.toJSON (lib.mapAttrs (_:
    lib.mapAttrs (_: v:
      if builtins.isList v
      then map (x: x * cfg.coinMultiplier) v
      else v * cfg.coinMultiplier))
  cfg.payouts));

  environmentData = render "environment_data.xml" "${tpl}/media/play/web_service/environment_data.xml.template";

  # dash reads a Python config module. No secrets in it: Postgres is peer
  # auth, there is no reCAPTCHA (the mesh is the gate) and no outgoing mail.
  pyBool = b:
    if b
    then "True"
    else "False";
  dashConfig = pkgs.writeText "config.py" ''
    ADDRESS = '127.0.0.1'
    PORT = ${toString cfg.dash.port}
    POSTGRES_HOST = ""
    POSTGRES_NAME = '${cfg.database.name}'
    POSTGRES_USER = '${cfg.database.user}'
    POSTGRES_PASSWORD = ""
    REDIS_ADDRESS = '${cfg.redis.address}'
    REDIS_PORT = ${toString cfg.redis.port}
    GCAPTCHA_URL = 'https://www.google.com/recaptcha/api/siteverify'
    GSITE_KEY = ""
    GSECRET_KEY = ""
    USERNAME_FORCE_CASE = True
    APPROVE_USERNAME = ${pyBool cfg.dash.approveUsernames}
    ACTIVATE_PLAYER = True
    LEGACY_ACTIVATE_REDIRECT = '${playUrl}'
    VANILLA_ACTIVATE_REDIRECT = '${playUrl}'
    EMAIL_METHOD = ""
    SITE_NAME = '${cfg.dash.siteName}'
    FROM_EMAIL = 'noreply@localhost'
    SENDGRID_API_KEY = ""
    SMTP_HOST = ""
    SMTP_PORT = 0
    SMTP_USER = ""
    SMTP_PASS = ""
    SMTP_SSL = False
    EMAIL_WHITELIST = []
    MAX_ACCOUNT_EMAIL = ${toString cfg.dash.maxAccountsPerEmail}
    STATIC_KEY = 'houdini'
    LEGACY_PLAY_LINK = '${playUrl}'
    VANILLA_PLAY_LINK = '${playUrl}'
    AUTH_TTL = 3600
    PASSWORD_REDIRECT = ""
    LOGIN_FAILURE_TIMER = 3600
    LOGIN_FAILURE_LIMIT = 5
    CJS_HOST = '${cfg.publicAddress}'
    CJS_PORT = ${toString cfg.snow.port}
  '';

  # dash reads everything relative to its working directory, avatar items
  # included, so it runs from this tree rather than from the package.
  dashRoot = pkgs.runCommand "houdini-dash-root" {} ''
    mkdir $out
    for entry in ${cfg.dash.package}/share/dash/*; do ln -s "$entry" $out/; done
    ln -s ${web.mediaDir}/media/avatar/paper $out/items
    ln -s ${dashConfig} $out/config.py
  '';

  dashUrl = "http://127.0.0.1:${toString cfg.dash.port}";
  toDash = path: {
    proxyPass = dashUrl + path;
    recommendedProxySettings = true;
  };

  crossdomain = pkgs.writeText "crossdomain.xml" ''
    <?xml version="1.0"?>
    <cross-domain-policy><allow-access-from domain="*" /></cross-domain-policy>
  '';
in {
  options.services.houdini = {
    enable = mkEnableOption "the Houdini Club Penguin server";

    package = mkOption {
      type = types.package;
      default = pkgs.callPackage ./package.nix {};
      defaultText = lib.literalExpression "pkgs.callPackage ./package.nix {}";
    };

    user = mkOption {
      type = types.str;
      default = "houdini";
    };
    group = mkOption {
      type = types.str;
      default = "houdini";
    };

    publicAddress = mkOption {
      type = types.str;
      example = "bastion.netbird.cloud";
      description = "Host clients use for the game sockets and the web client. Baked into servers.xml and the play page.";
    };

    listenAddress = mkOption {
      type = types.str;
      default = "0.0.0.0";
      description = "Where the login and world servers listen; 127.0.0.1 when only the Ruffle bridges reach them.";
    };

    timezone = mkOption {
      type = types.str;
      default =
        if config.time.timeZone != null
        then config.time.timeZone
        else "UTC";
      defaultText = lib.literalExpression "config.time.timeZone";
    };

    defaultClient = mkOption {
      type = types.enum ["vanilla" "legacy"];
      default = "vanilla";
    };

    expireMembership = mkOption {
      type = types.bool;
      default = false;
      description = "When false every penguin is a member, with no membership records needed.";
    };

    autoBuddies = mkOption {
      type = types.bool;
      default = false;
      description = "Make every penguin a buddy of every other penguin when they log in.";
    };

    reusableCodes = mkOption {
      type = types.bool;
      default = false;
      description = "Let a penguin redeem the same unlock code any number of times.";
    };

    coinMultiplier = mkOption {
      type = types.ints.positive;
      default = 1;
      example = 10;
      description = "Multiplies what every multiplayer game pays, Card-Jitsu Snow included.";
    };

    payouts = mkOption {
      type = with types; attrsOf (attrsOf (either ints.unsigned (listOf ints.unsigned)));
      default = {
        mancala = {
          win = 10;
          lose = 5;
          tie = 5;
        };
        four = {
          win = 10;
          lose = 5;
          tie = 5;
        };
        sled.places = [20 10 5 5];
        treasurehunt.multiplier = 1;
      };
      description = ''
        Coins each multiplayer game pays before coinMultiplier, as Club Penguin had
        them. Houdini pays from this and the play page's entry screen shows it.
      '';
    };

    clientYearsBack = mkOption {
      type = types.ints.unsigned;
      default = 0;
      example = 10;
      description = ''
        Tell clients the date is this many years ago. Party content unlocks by that
        date, so this is what puts an overlaid party on its original calendar.
      '';
    };

    party = {
      start = mkOption {
        type = types.nullOr (types.strMatching "[0-9]{4}-[0-9]{2}-[0-9]{2}");
        default = null;
        example = "2016-11-30";
        description = ''
          First day of the party whose media is being served, in the date clients are
          told. The 2015-on parties take their current day from the server and unlock
          by it; null sends them nothing, which leaves every day unlocked.
        '';
      };
      days = mkOption {
        type = types.ints.unsigned;
        default = 0;
        description = "Length of that party in days.";
      };
    };

    extraArgs = mkOption {
      type = types.listOf types.str;
      default = [];
      description = "Extra bootstrap.py flags passed to every server.";
    };

    login.port = mkOption {
      type = types.port;
      default = 6112;
    };

    worlds = mkOption {
      type = types.attrsOf (types.submodule worldOpts);
      default.blizzard = {
        id = 3100;
        port = 9875;
      };
    };

    database = {
      name = mkOption {
        type = types.str;
        default = "houdini";
      };
      user = mkOption {
        type = types.str;
        default = cfg.user;
        defaultText = lib.literalExpression "config.services.houdini.user";
        description = "Postgres role; authenticated by peer over the unix socket, so it must match the unix user.";
      };
      socketDir = mkOption {
        type = types.str;
        default = "/run/postgresql";
      };
    };

    redis = {
      createLocally = mkOption {
        type = types.bool;
        default = true;
      };
      address = mkOption {
        type = types.str;
        default = "127.0.0.1";
      };
      port = mkOption {
        type = types.port;
        default = 6380;
      };
    };

    web = {
      enable = mkEnableOption "the AS3 web client (play page and media) through nginx";
      mediaDir = mkOption {
        type = types.either types.path types.str;
        default = vanilla-media;
        defaultText = lib.literalExpression "inputs.vanilla-media";
        description = ''
          Checkout of https://git.solero.me/solero/vanilla-media (play/ and media/).
          Defaults to the flake input, pinned by the lock; a string path serves a
          checkout from outside the store instead.
        '';
      };
      overlayDir = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/var/lib/club-penguin-overlay";
        description = ''
          Directory outside the store whose files shadow the media, laid out like
          the URL: `<overlayDir>/media/play/...`. A party is a set of replaced SWFs
          and JSON, so dropping them here turns it on and emptying it turns it off,
          with no rebuild. Needs publicUrl.
        '';
      };
      publicUrl = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "https://penguin.example.com";
        description = ''
          URL players open, when a reverse proxy fronts the play vhost. Media then
          moves under /media on the same origin and the WebSockets follow the scheme.
          Null serves play and media on their own ports of publicAddress.
        '';
      };
      listenAddresses = mkOption {
        type = types.listOf types.str;
        default = ["0.0.0.0" "[::]"];
        description = "nginx listen addresses for the play and media vhosts.";
      };
      playPort = mkOption {
        type = types.port;
        default = 8090;
      };
      mediaPort = mkOption {
        type = types.port;
        default = 8091;
      };

      ruffle = {
        enable =
          mkEnableOption "Ruffle on the play page, so browsers without Flash can play"
          // {default = true;};
        package = mkOption {
          type = types.package;
          default = pkgs.callPackage ./ruffle.nix {};
          defaultText = lib.literalExpression "pkgs.callPackage ./ruffle.nix {}";
        };
        bridgePortOffset = mkOption {
          type = types.int;
          default = 10000;
          description = "Each game port's websockify bridge listens on loopback at port + this.";
        };
      };
    };

    dash = {
      enable = mkEnableOption "dash, for sign-up with the paper doll, avatars and password reset; needs web.enable";
      package = mkOption {
        type = types.package;
        default = pkgs.callPackage ./dash.nix {src = dashSrc;};
        defaultText = lib.literalExpression "pkgs.callPackage ./dash.nix {src = inputs.dash;}";
      };
      port = mkOption {
        type = types.port;
        default = 3000;
        description = "Loopback port; nginx is what clients reach.";
      };
      approveUsernames = mkOption {
        type = types.bool;
        default = true;
        description = "When false, other players see a placeholder name until a moderator approves it.";
      };
      siteName = mkOption {
        type = types.str;
        default = "Club Penguin";
      };
      maxAccountsPerEmail = mkOption {
        type = types.int;
        default = 5;
      };
    };

    snow = {
      enable = mkEnableOption "Card-Jitsu Snow through Snowflake; dash tells the client where it is, so it needs dash.enable";
      package = mkOption {
        type = types.package;
        default = pkgs.callPackage ./snowflake.nix {src = snowflakeSrc;};
        defaultText = lib.literalExpression "pkgs.callPackage ./snowflake.nix {src = inputs.snowflake;}";
      };
      port = mkOption {
        type = types.port;
        default = 7002;
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.worlds != {};
        message = "services.houdini.worlds must define at least one world.";
      }
      {
        assertion = lib.all (p: bridgePort p <= 65535) (lib.attrValues bridges);
        message = "services.houdini.web.ruffle.bridgePortOffset pushes a bridge past port 65535.";
      }
      {
        assertion = web.overlayDir != null -> singleOrigin;
        message = "services.houdini.web.overlayDir is only wired into the single-origin vhost; set web.publicUrl too.";
      }
      {
        assertion = cfg.snow.enable -> cfg.dash.enable;
        message = "services.houdini.snow is announced to the client by dash; enable services.houdini.dash too.";
      }
      {
        assertion = cfg.dash.enable -> web.enable;
        message = "services.houdini.dash is reached through the web vhosts; enable services.houdini.web too.";
      }
    ];

    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
    };
    users.groups.${cfg.group} = {};

    environment.systemPackages = [
      (pkgs.writeShellScriptBin "houdini-adduser" ''
        export PGHOST=${cfg.database.socketDir}
        exec ${pkgs.util-linux}/bin/runuser -u ${cfg.user} -- \
          ${cfg.package}/bin/houdini-adduser --database-url '${dbUrl}' "$@"
      '')
    ];

    services.postgresql = {
      enable = true;
      ensureDatabases = [cfg.database.name];
      ensureUsers = [
        {
          name = cfg.database.user;
          ensureDBOwnership = cfg.database.user == cfg.database.name;
        }
      ];
    };

    services.redis.servers.houdini = mkIf cfg.redis.createLocally {
      enable = true;
      bind = cfg.redis.address;
      inherit (cfg.redis) port;
    };

    systemd.services =
      {
        # houdini.sql drops and recreates everything, so it only runs on an empty
        # database. Schema upgrades from upstream are applied by hand.
        houdini-db-init = {
          description = "Load the Houdini schema into an empty database";
          after = ["postgresql.service" "postgresql-setup.service"];
          requires = ["postgresql.service"];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = cfg.user;
          };
          path = [config.services.postgresql.package];
          script = ''
            if [ "$(psql -h ${cfg.database.socketDir} -d ${cfg.database.name} -tAc "SELECT to_regclass('public.penguin') IS NOT NULL")" != t ]; then
              psql -h ${cfg.database.socketDir} -d ${cfg.database.name} -v ON_ERROR_STOP=1 -f ${cfg.package}/share/houdini/houdini.sql
              # The schema seeds a sample account with a published password.
              psql -h ${cfg.database.socketDir} -d ${cfg.database.name} -v ON_ERROR_STOP=1 -c "DELETE FROM penguin WHERE username = 'basil'"
            fi
            psql -h ${cfg.database.socketDir} -d ${cfg.database.name} -v ON_ERROR_STOP=1 -f ${./additions.sql}
            # Upstream's coin check banned honest replays; the fork no longer issues
            # these, so lift any left over (and the permaban a third one sets).
            psql -h ${cfg.database.socketDir} -d ${cfg.database.name} -v ON_ERROR_STOP=1 \
              -c "UPDATE penguin SET permaban = false WHERE id IN (SELECT penguin_id FROM ban WHERE comment = 'Coins overdose')" \
              -c "DELETE FROM ban WHERE comment = 'Coins overdose'"
          '';
        };

        houdini-login = serverUnit "Houdini login server" ["login" "--port" (toString cfg.login.port)];

        houdini-snow = mkIf cfg.snow.enable (lib.recursiveUpdate (serverUnit "Snowflake, the Card-Jitsu Snow server" []) {
          # Empty host and password: peer auth over the socket PGHOST names.
          environment = {
            LISTEN_ADDRESS = cfg.listenAddress;
            PORT = toString cfg.snow.port;
            POSTGRES_HOST = "";
            POSTGRES_USER = cfg.database.user;
            POSTGRES_PASSWORD = "";
            POSTGRES_DBNAME = cfg.database.name;
            REDIS_HOST = cfg.redis.address;
            REDIS_PORT = toString cfg.redis.port;
            MEDIA_LOCATION = mediaUrl;
            # The play client anchors windows at their centre, so without this
            # the player select lands in the bottom-right corner, off screen.
            APPLY_WINDOWMANAGER_OFFSET = "True";
            COIN_MULTIPLIER = toString cfg.coinMultiplier;
          };
          serviceConfig.ExecStart = lib.getExe cfg.snow.package;
        });

        houdini-dash = mkIf cfg.dash.enable (lib.recursiveUpdate (serverUnit "Houdini dash web services" []) {
          serviceConfig = {
            ExecStart = "${lib.getExe cfg.dash.package} -c config.py";
            WorkingDirectory = dashRoot;
          };
        });
      }
      // lib.optionalAttrs (web.enable && ruffle.enable) (lib.mapAttrs' (name: port:
        lib.nameValuePair "houdini-ws-${name}" {
          description = "WebSocket bridge to Houdini ${name} for Ruffle";
          wantedBy = ["multi-user.target"];
          after = ["network.target"];
          serviceConfig = {
            ExecStart = "${lib.getExe pkgs.python3Packages.websockify} 127.0.0.1:${toString (bridgePort port)} 127.0.0.1:${toString port}";
            DynamicUser = true;
            Restart = "on-failure";
            RestartSec = 5;
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateDevices = true;
          };
        })
      bridges)
      // lib.mapAttrs' (name: w: let
        unit = serverUnit "Houdini world ${w.displayName}" [
          "world"
          "-id"
          (toString w.id)
          "--name"
          w.displayName
          "--port"
          (toString w.port)
          "--lang"
          w.lang
          "--capacity"
          (toString w.capacity)
        ];
      in
        lib.nameValuePair "houdini-world-${name}" (unit
          // {
            after = unit.after ++ ["houdini-login.service"];
            wants = ["houdini-login.service"];
          }))
      cfg.worlds;

    services.nginx = mkIf web.enable {
      enable = true;
      virtualHosts = {
        houdini-play = {
          listen = listenOn web.playPort;
          root = "${web.mediaDir}/play";
          # Ruffle fetches SWFs with fetch(), which needs CORS; Flash itself didn't.
          extraConfig = lib.optionalString (ruffle.enable && singleOrigin) "add_header Access-Control-Allow-Origin * always;";
          locations =
            {
              # Internal rewrites: alias on a URI ending in / gets index.html appended.
              "= /".extraConfig = "rewrite ^ /en/index.html last;";
              "= /servers.xml".alias = serversXml;
              "= /crossdomain.xml".alias = crossdomain;
            }
            // lib.mergeAttrsList (map (lang: {
              "= /${lang}/".extraConfig = "rewrite ^ /${lang}/index.html last;";
              "= /${lang}/index.html".alias = playIndex lang;
            }) ["en" "es" "pt" "fr"])
            # The routes wand's nginx template sends to dash. nginx takes the first
            # matching regex, so the ones with a trailing token must sort first.
            // lib.optionalAttrs cfg.dash.enable {
              "~ ^/(.*)/penguin/create" = toDash "/create/vanilla/$1";
              "/penguin/create" = toDash "/create/vanilla/en";
              "~ ^/(.*)/penguin/activate/(.*)" = toDash "/activate/vanilla/$1/$2" // {priority = 900;};
              "~ ^/(.*)/penguin/activate" = toDash "/activate/vanilla/$1";
              "/penguin/activate" = toDash "/activate/vanilla/en";
              "~ ^/(.*)/penguin/forgot-password/(.*)" = toDash "/password/$1/$2" // {priority = 900;};
              "~ ^/(.*)/penguin/forgot-password" = toDash "/password/$1";
              "/penguin/forgot-password" = toDash "/password/en";
              "~ ^/avatar/(.*)/cp$" = toDash "/avatar/$1$is_args$args";
              "~ ^/(.*)/web-service/snfgenerator/session$" = toDash "/session$is_args$args";
              "/api/v0.2/xxx/game/get/world-name-service/start_world_request" = toDash "/swrequest";
              "/manager" = toDash "/manager";
            }
            // lib.optionalAttrs ruffle.enable ({
                "/ruffle/".alias = "${ruffle.package}/";
              }
              // lib.mapAttrs' (name: port:
                lib.nameValuePair "= /ws/${name}" {
                  proxyPass = "http://127.0.0.1:${toString (bridgePort port)}";
                  proxyWebsockets = true;
                  # A game session is one long-lived socket.
                  extraConfig = "proxy_read_timeout 1d;";
                })
              bridges)
            // lib.optionalAttrs singleOrigin (mediaLocations "/media")
            # Snowflake hands the client its asset root as host + /game, path dropped.
            // lib.optionalAttrs (singleOrigin && cfg.snow.enable) {"/game/".alias = "${web.mediaDir}/media/game/";};
        };

        houdini-media = mkIf (!singleOrigin) {
          listen = listenOn web.mediaPort;
          root = "${web.mediaDir}/media";
          extraConfig = lib.optionalString ruffle.enable "add_header Access-Control-Allow-Origin * always;";
          locations = mediaLocations "";
        };
      };
    };
  };
}
