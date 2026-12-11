{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.appliance;
in
{
  environment.etc.traefik.source = lib.mkForce "/var/lib/appliance/live";

  systemd.services.traefik = {
    description = "Traefik";
    after = [
      "network-online.target"
      "nftables.service"
      "appliance-gate.service"
    ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      # appliance-params selects the Traefik Hub binary in a drop-in.
      ExecStart = "${cfg.binaries}/bin/traefik --configFile=/etc/traefik/traefik.yaml";
      # kill is not in ExecPaths. The "+" runs it outside the sandbox.
      ExecReload = "+${pkgs.coreutils}/bin/kill -HUP $MAINPID";
      User = "traefik";
      Group = "traefik";
      # systemd sees a SIGHUP that stops Traefik during its start as a clean exit.
      Restart = "always";
      RestartSec = 2;
      StateDirectory = "traefik";
      WorkingDirectory = "/var/lib/traefik";
      LimitNOFILE = 1048576;
      AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
      CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
      NoNewPrivileges = true;
      # Traefik must not start a program. Only its own binaries can run.
      NoExecPaths = [ "/" ];
      ExecPaths = [ "${cfg.binaries}/bin" ];
      # Traefik sees only its own state and the appliance files under /var/lib.
      TemporaryFileSystem = [ "/var/lib:ro" ];
      BindReadOnlyPaths = [ "/var/lib/appliance" ];
      BindPaths = [ "/var/lib/traefik" ];
      ProtectKernelLogs = true;
      RestrictNamespaces = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = [ "@system-service" ];
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
    };
  };
}
