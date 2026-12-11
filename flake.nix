{
  description = "Traefik VM appliance";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      images = import ./nix/images.nix;
      release = name: pkgs.lib.removePrefix "v" images.${name}.finalImageTag;
      binaries = pkgs.callPackage ./nix/pkgs/binaries.nix { };
      appliance-py = pkgs.callPackage ./nix/pkgs/appliance-py.nix { };
    in
    {
      nixosModules = {
        default = ./nix/modules;
        nutanix = ./nix/platforms/nutanix.nix;
      };

      nixosConfigurations.nutanix = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          self.nixosModules.default
          self.nixosModules.nutanix
        ];
      };

      packages.${system} = {
        inherit binaries appliance-py;
        # The channel copy adds 200 MiB that a VM without Nix never reads.
        qcow2 = import "${nixpkgs}/nixos/lib/make-disk-image.nix" {
          inherit (nixpkgs) lib;
          inherit (self.nixosConfigurations.nutanix) config pkgs;
          name = "traefik-appliance-image";
          baseName = "traefik-appliance";
          format = "qcow2-compressed";
          partitionTableType = "legacy";
          copyChannel = false;
        };
        # The documentation site. .github/workflows/docs.yml publishes it.
        # --strict stops the build at a broken link or anchor.
        docs-site =
          pkgs.runCommand "traefik-appliance-docs" { nativeBuildInputs = [ pkgs.zensical ]; }
            ''
              cp -r ${./docs} docs
              cp ${./zensical.toml} zensical.toml
              chmod -R u+w docs
              HOME=$TMPDIR zensical build --clean --strict
              cp -r site $out
            '';
        default = self.packages.${system}.qcow2;
      };

      checks.${system} = {
        binaries-version = pkgs.runCommand "binaries-version" { } ''
          ${binaries}/bin/traefik version | grep -F ${release "traefik"}
          ${binaries}/bin/traefik-hub version | grep -F ${release "traefik-hub"}
          ${binaries}/bin/git-sync --version | grep -F ${images.git-sync.finalImageTag}
          touch $out
        '';
        scripts =
          pkgs.runCommand "scripts-tests"
            { nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.pytest ])) ]; }
            ''
              cp -r ${./scripts} scripts
              mkdir nix && cp ${./nix/images.nix} nix/images.nix
              PYTHONDONTWRITEBYTECODE=1 python -m pytest -q -p no:cacheprovider scripts/tests
              touch $out
            '';
        terraform-scripts =
          pkgs.runCommand "terraform-scripts-tests"
            {
              nativeBuildInputs = [
                pkgs.jq
                pkgs.shellcheck
              ];
            }
            ''
              cp -r ${./terraform} terraform
              shellcheck terraform/modules/*/scripts/*.sh terraform/modules/*/tests/*.sh
              for test in terraform/modules/*/tests/*_test.sh; do bash "$test"; done
              touch $out
            '';
        pytest = appliance-py;
        docs = self.packages.${system}.docs-site;
        boot = import ./nix/tests/boot.nix { inherit pkgs; };
        config = import ./nix/tests/config.nix { inherit pkgs; };
        shutdown = import ./nix/tests/shutdown.nix { inherit pkgs; };
        sops = import ./nix/tests/sops.nix { inherit pkgs; };
        telemetry = import ./nix/tests/telemetry.nix { inherit pkgs; };
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = [
          (pkgs.python3.withPackages (p: [
            p.pyyaml
            p.jsonschema
            p.pytest
          ]))
        ];
      };
    };
}
