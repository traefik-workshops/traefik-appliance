{ config, pkgs, ... }:
{
  systemd.services.appliance-gate = {
    description = "Open the gate while Traefik answers the revision probe";
    wantedBy = [ "multi-user.target" ];
    after = [ "nftables.service" ];
    partOf = [ "nftables.service" ];
    path = [ pkgs.nftables ];
    # The rules stay when the service stops, so a stopped gate must be a closed gate.
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      ExecStart = "${config.appliance.pythonPackage}/bin/appliance-gate";
      ExecStopPost = "-${config.appliance.pythonPackage}/bin/appliance-gate --close";
      Restart = "always";
      RestartSec = 1;
      StandardOutput = "journal+console";
    };
  };
}
