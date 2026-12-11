{ lib, pkgs, ... }:
{
  imports = [
    ./base.nix
    ./params.nix
    ./identity.nix
    ./firewall.nix
    ./gate.nix
    ./git-sync.nix
    ./apply.nix
    ./traefik.nix
    ./motd.nix
  ];

  options.appliance = {
    version = lib.mkOption {
      type = lib.types.str;
      default = lib.removeSuffix "\n" (builtins.readFile ../../VERSION);
      description = "The appliance version that the responses report.";
    };
    pythonPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/appliance-py.nix { };
      description = "The package with the appliance commands.";
    };
    binaries = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/binaries.nix { };
      description = "The package with traefik, traefik-hub and git-sync.";
    };
  };
}
