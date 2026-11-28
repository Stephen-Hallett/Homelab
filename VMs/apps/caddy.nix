{
  pkgs,
  lib,
  config,
  ...
}:
let
  apis = {
    savings      = "100.74.152.81:8181";
    bustimer     = "100.111.121.51:8081";
    dailytracker = "100.111.121.51:8082";
    calories     = "100.74.152.81:4000";
  };

  stateName = "openapi-merged";
  outDir = "/var/lib/${stateName}";

  specUrls = lib.mapAttrs (_: backend: "http://${backend}/openapi.json") apis;

  mergeScript = pkgs.writers.writePython3Bin "merge-openapi"
    { flakeIgnore = [ "E501" "W292" ]; }
    (builtins.readFile ./merge-openapi.py);

  routes = lib.concatStringsSep "\n" (lib.mapAttrsToList (name: backend: ''
    handle_path /${name}/* {
      reverse_proxy ${backend}
    }
  '') apis);
in
{
  config = {
    environment.systemPackages = [ pkgs.caddy ];

    services.caddy = {
      enable = true;
      user = "caddy";
      email = "stevohallett@gmail.com";
      package = pkgs.caddy.withPlugins {
        plugins = [ "github.com/caddy-dns/cloudflare@v0.2.1" ];
        hash = "sha256-Gsuo+ripJSgKSYOM9/yl6Kt/6BFCA6BuTDvPdteinAI=";
      };
      extraConfig = ''
        api.stephenhallett.nz {
          tls {
            dns cloudflare ${builtins.readFile config.sops.secrets.cloudflare.path}
          }

          handle /openapi.json {
            root * ${outDir}
            file_server
          }

          ${routes}
        }
      '';
    };

    # --- OpenAPI spec merge ---
    # Code to merge all openapi specs into one combined version
    users.users.openapi-merge = {
      isSystemUser = true;
      group = "openapi-merge";
    };
    users.groups.openapi-merge = { };

    systemd.services.openapi-merge = {
      description = "Merge sub-API OpenAPI specs";
      after = [ "network-online.target" "tailscaled.service" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        User = "openapi-merge";
        Group = "openapi-merge";
        StateDirectory = stateName;
        StateDirectoryMode = "0755"; # so the caddy user can read the output
        ExecStart = "${mergeScript}/bin/merge-openapi ${pkgs.writeText "openapi-services.json" (builtins.toJSON specUrls)} ${outDir}";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
      };
    };

    systemd.timers.openapi-merge = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitActiveSec = "5min";
      };
    };
  };
}