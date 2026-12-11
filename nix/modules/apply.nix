{ config, pkgs, ... }:
let
  cfg = config.appliance;
  common = {
    path = [
      config.systemd.package
      pkgs.sops
    ];
    after = [
      "appliance-params.service"
      "cloud-init.service"
      "nftables.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
  };
  # The apply step runs as root and reads files from Git, so it can write only its own state.
  sandbox = {
    Type = "oneshot";
    ProtectSystem = "strict";
    ReadWritePaths = [
      "/var/lib/appliance"
      "/run/appliance"
    ];
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    NoNewPrivileges = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
    # sops can call a key service that a SOPS file from Git names. The apply
    # step needs only the revision probe on the loopback address.
    IPAddressAllow = "localhost";
    IPAddressDeny = "any";
    RestrictNamespaces = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    SystemCallArchitectures = "native";
    StandardOutput = "journal+console";
  };
in
{
  systemd.tmpfiles.rules = [ "d /run/appliance 0755 root root -" ];

  systemd.paths.appliance-apply = {
    description = "Apply each Git sync";
    wantedBy = [ "multi-user.target" ];
    pathConfig.PathModified = "/var/lib/appliance/git/.synced";
  };

  # The path unit does not see a sync while the service runs, and a failed run
  # needs a new try. The timer starts the service again in both cases.
  systemd.timers.appliance-apply = {
    description = "Apply the synced configuration again";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnActiveSec = "60s";
      OnUnitInactiveSec = "60s";
      # The default accuracy of 1 min can delay a run by up to 60 s more.
      AccuracySec = "1s";
    };
  };

  systemd.services.appliance-apply = common // {
    description = "Apply the synced Traefik configuration";
    after = common.after ++ [ "appliance-apply-boot.service" ];
    serviceConfig = sandbox // {
      ExecStart = "${cfg.pythonPackage}/bin/appliance-apply";
    };
  };

  systemd.services.appliance-apply-boot = common // {
    description = "Start Traefik from the applied configuration";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = sandbox // {
      RemainAfterExit = true;
      ExecStart = "${cfg.pythonPackage}/bin/appliance-apply --boot";
    };
  };
}
