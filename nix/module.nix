# services.houdini: login server, world servers, their Postgres and Redis, and
# optionally the AS3 ("vanilla") web client served by nginx.
{wand}: {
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
    ]
    ++ lib.optional cfg.expireMembership "--expire-membership"
    ++ lib.optional cfg.autoBuddies "--auto-buddies"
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
  playUrl = "http://${cfg.publicAddress}:${toString web.playPort}";
  mediaUrl = "http://${cfg.publicAddress}:${toString web.mediaPort}";

  # wand's templates are dockerize/Go templates; these are the only fields the
  # vanilla ones use.
  render = name: path:
    pkgs.writeText name (lib.replaceStrings
      ["{{ .Env.WEB_VANILLA_MEDIA }}" "{{ .Env.WEB_VANILLA_PLAY }}" "{{ (parseUrl .Env.WEB_VANILLA_PLAY).Host }}"]
      [mediaUrl playUrl "${cfg.publicAddress}:${toString web.playPort}"]
      (builtins.readFile path));

  tpl = "${wand}/templates/vanilla-media";
  playIndex = lang: render "index-${lang}.html" "${tpl}/play/${lib.optionalString (lang != "en") "${lang}/"}index.html.template";
  environmentData = render "environment_data.xml" "${tpl}/media/play/web_service/environment_data.xml.template";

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
        type = types.str;
        default = "/var/lib/houdini-media/vanilla-media";
        description = ''
          Checkout of https://git.solero.me/solero/vanilla-media (play/ and media/).
          Several GB of game assets, so it lives outside the store and is cloned by hand.
        '';
      };
      playPort = mkOption {
        type = types.port;
        default = 8090;
      };
      mediaPort = mkOption {
        type = types.port;
        default = 8091;
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.worlds != {};
        message = "services.houdini.worlds must define at least one world.";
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
          '';
        };

        houdini-login = serverUnit "Houdini login server" ["login" "--port" (toString cfg.login.port)];
      }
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
          listen = [
            {
              addr = "0.0.0.0";
              port = web.playPort;
            }
            {
              addr = "[::]";
              port = web.playPort;
            }
          ];
          root = "${web.mediaDir}/play";
          locations =
            {
              "= /".alias = playIndex "en";
              "= /servers.xml".alias = serversXml;
              "= /crossdomain.xml".alias = crossdomain;
            }
            // lib.listToAttrs (map (lang: lib.nameValuePair "= /${lang}/" {alias = playIndex lang;}) ["en" "es" "pt" "fr"]);
        };

        houdini-media = {
          listen = [
            {
              addr = "0.0.0.0";
              port = web.mediaPort;
            }
            {
              addr = "[::]";
              port = web.mediaPort;
            }
          ];
          root = "${web.mediaDir}/media";
          locations = {
            "= /play/web_service/environment_data.xml".alias = environmentData;
            "= /play/servers.xml".alias = serversXml;
            "= /crossdomain.xml".alias = crossdomain;
          };
        };
      };
    };

    # nginx reads the checkout; it is created by hand, so only the parent exists.
    systemd.tmpfiles.rules = lib.optional web.enable "d /var/lib/houdini-media 0755 root root -";
  };
}
