{ modulesPath, ... }:
{
  imports = [
    "${modulesPath}/profiles/qemu-guest.nix"
    "${modulesPath}/virtualisation/disk-image.nix"
  ];

  image.efiSupport = false;

  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200"
  ];
  boot.growPartition = true;
}
