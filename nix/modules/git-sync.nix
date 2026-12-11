{ config, pkgs, ... }:
let
  cfg = config.appliance;
  root = "/var/lib/appliance/git";
in
{
  systemd.tmpfiles.rules = [ "d ${root} 0755 appliance-git appliance-git -" ];

  systemd.services.git-sync = {
    description = "Sync the Traefik configuration from Git";
    wantedBy = [ "multi-user.target" ];
    after = [
      "appliance-params.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
    unitConfig.ConditionPathExists = "/var/lib/appliance/git-sync.env";
    path = [
      pkgs.git
      pkgs.openssh
    ];
    environment = {
      HOME = "/var/lib/appliance-git";
      GIT_SSL_CAINFO = "/etc/ssl/certs/ca-certificates.crt";
    };
    serviceConfig = {
      User = "appliance-git";
      Group = "appliance-git";
      EnvironmentFile = "/var/lib/appliance/git-sync.env";
      ExecStart = "${cfg.binaries}/bin/git-sync --root=${root} --link=current --touch-file=${root}/.synced --max-failures=-1 --stale-worktree-timeout=10m";
      Restart = "always";
      RestartSec = 5;
      StateDirectory = "appliance-git";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      ReadWritePaths = [ root ];
    };
  };
}
