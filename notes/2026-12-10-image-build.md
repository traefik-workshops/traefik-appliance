# How the flake builds the qcow2 image

Date: 2026-12-10.

## Decision

The output `qcow2` calls `nixos/lib/make-disk-image.nix` directly, with
`copyChannel = false` and the format `qcow2-compressed`. The platform module
`nix/platforms/nutanix.nix` imports `virtualisation/disk-image.nix` with
`image.efiSupport = false`. This gives the same root file system, GRUB for
legacy BIOS, `growPartition` and `autoResize` as `system.build.images.qemu`.

## Reason

`system.build.images.qemu` gave a qcow2 file of 2.2 GiB:

- It copies the nixpkgs source into the image as a channel (207 MiB). The VM
  has no Nix, so nothing reads it.
- It does not compress the clusters.

The direct call gives 662 MiB. AHV and `qemu-img` read compressed qcow2 files.

A NixOS configuration without the disk-image module also fails `nix flake check`:
GRUB has no device. The import of the module in the platform module fixes this.

## Check

The release image booted in QEMU with KVM, a virtio-scsi disk, a config drive
on an IDE CD-ROM and legacy BIOS. The console showed the host name of the
user-data, `appliance: identity ssh-ed25519 ...` and
`appliance: parameters applied`. growpart and the root file system resize ran.
