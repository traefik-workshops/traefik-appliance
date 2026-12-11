{ config, pkgs, ... }:
let
  cfg = config.appliance;
  service = {
    path = [ config.systemd.package ];
    environment = {
      APPLIANCE_SYSTEM_CA = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      APPLIANCE_VERSION = cfg.version;
      APPLIANCE_HUB_BINARY = "${cfg.binaries}/bin/traefik-hub";
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      StandardOutput = "journal+console";
    };
  };
in
{
  # cloud-init stores the user-data only in its network stage, after networkd starts.
  # See notes/2026-12-10-params-order.md.
  systemd.services.appliance-params-stored = service // {
    description = "Render the stored appliance parameters before the network starts";
    wantedBy = [ "multi-user.target" ];
    after = [ "cloud-init-local.service" ];
    before = [
      "systemd-networkd.service"
      "network-pre.target"
    ];
    wants = [ "network-pre.target" ];
    serviceConfig = service.serviceConfig // {
      ExecStart = "${cfg.pythonPackage}/bin/appliance-params --stored-only";
    };
  };

  systemd.services.appliance-params = service // {
    description = "Validate and render the appliance parameters";
    wantedBy = [ "multi-user.target" ];
    after = [
      "cloud-init.service"
      "appliance-params-stored.service"
    ];
    serviceConfig = service.serviceConfig // {
      ExecStart = "${cfg.pythonPackage}/bin/appliance-params";
    };
  };
}
