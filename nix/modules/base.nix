{ lib, pkgs, ... }:
{
  system.stateVersion = "26.11";

  nix.enable = false;
  documentation.enable = false;
  environment.defaultPackages = [ ];
  environment.systemPackages = [
    pkgs.curl
    pkgs.jq
  ];

  users.mutableUsers = true;
  users.users.root.hashedPassword = "!";
  users.users.traefik = {
    isSystemUser = true;
    group = "traefik";
  };
  users.groups.traefik = { };
  users.users.appliance-git = {
    isSystemUser = true;
    group = "appliance-git";
  };
  users.groups.appliance-git = { };

  networking.hostName = "";
  networking.useNetworkd = true;
  networking.useDHCP = false;
  systemd.network.wait-online.anyInterface = true;
  systemd.network.networks."99-appliance-fallback" = {
    matchConfig.Type = "ether";
    networkConfig.DHCP = "ipv4";
  };

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };
  security.sudo.extraConfig = "@includedir /etc/sudoers.d";

  services.cloud-init = {
    enable = true;
    settings = {
      datasource_list = [
        "ConfigDrive"
        "NoCloud"
      ];
      disable_root = true;
      users = [ ];
      network.config = "disabled";
      cloud_init_modules = [
        "migrator"
        "seed_random"
        "bootcmd"
        "write-files"
        "growpart"
        "resizefs"
        "set_hostname"
        "update_hostname"
        "rsyslog"
        "users-groups"
        # In cloud-init.service, which runs before sshd-keygen: the ssh module deletes the host keys.
        "ssh"
      ];
      cloud_config_modules = [
        "disk_setup"
        "mounts"
        "ssh-import-id"
        "timezone"
        "disable-ec2-metadata"
        "runcmd"
      ];
    };
  };

  services.journald.settings.Journal.SystemMaxUse = "500M";

  environment.etc."ssl/certs/ca-certificates.crt".source = lib.mkForce "/var/lib/appliance/ca-bundle.pem";

  systemd.tmpfiles.rules = [ "d /var/lib/appliance 0755 root root -" ];
}
