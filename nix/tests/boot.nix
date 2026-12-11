{ pkgs }:
let
  t = import ./lib.nix { inherit pkgs; };
  ip = node: node.networking.primaryIPAddress;
  git = {
    source = "git";
    git.url = "git://git.invalid/conf.git";
  };
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  {
    name = "appliance-boot";

    nodes.appliance = t.applianceNode {
      netMatch = "Name=eth1";
      userData =
        config:
        t.cloudConfig {
          hostname = "edge-1";
          users = [
            {
              name = "alice";
              sudo = "ALL=(ALL) NOPASSWD:ALL";
              ssh_authorized_keys = [ t.keys.snakeOilEd25519PublicKey ];
            }
            {
              name = "bob";
              ssh_authorized_keys = [ t.keys.snakeOilPublicKey ];
            }
          ];
          write_files = [
            {
              path = "/var/lib/appliance/secrets/test.pem";
              content = "TEST";
            }
          ];
          traefik_appliance = {
            version = 1;
            network.address = "${ip config}/24";
            config = git;
          };
        };
    };

    nodes.invalid = t.applianceNode {
      userData =
        _:
        t.cloudConfig {
          traefik_appliance = {
            version = 9;
            config = git;
          };
        };
    };

    nodes.client = t.clientNode;

    testScript = ''
      ip = "${ip nodes.appliance}"
      ssh = "ssh -n -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=5"
      alice = f"{ssh} -i /root/alice alice@{ip}"
      bob = f"{ssh} -i /root/bob bob@{ip}"

      start_all()
      client.succeed("install -m 600 ${t.keys.snakeOilEd25519PrivateKey} /root/alice")
      client.succeed("install -m 600 ${t.keys.snakeOilPrivateKey} /root/bob")
      appliance.wait_for_unit("multi-user.target")

      with subtest("cloud-init applies the host name, the files and the static address"):
          appliance.wait_for_unit("cloud-final.service")
          assert appliance.succeed("hostname").strip() == "edge-1"
          appliance.succeed("test -f /var/lib/appliance/secrets/test.pem")
          appliance.succeed(f"grep -Fx 'Address={ip}/24' /run/systemd/network/10-appliance.network")
          appliance.succeed(f"ip -4 -o addr show dev eth1 | grep -F 'inet {ip}/24'")
          appliance.succeed("test -f /var/lib/appliance/settings.json")
          appliance.wait_for_unit("cloud-final.service")
          failed = appliance.succeed("systemctl list-units --failed --no-legend --plain")
          assert failed.strip() == "", failed

      with subtest("users"):
          client.wait_until_succeeds(f"{alice} true", timeout=120)
          client.succeed(f"{alice} sudo -n true")
          client.succeed(f"{bob} true")
          client.fail(f"{bob} sudo -n true")
          client.fail(f"{ssh} -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive alice@{ip} true")
          client.fail(f"{ssh} -i /root/alice root@{ip} true")

      with subtest("login messages"):
          docs = "Documentation: https://traefik-workshops.github.io/traefik-appliance/"
          motd = appliance.succeed("grep -o 'motd=[^ ]*' /etc/pam.d/sshd | cut -d= -f2").strip()
          appliance.succeed(f"grep -F 'Traefik appliance ' {motd}")
          appliance.succeed(f"grep -F '{docs}' {motd}")
          appliance.succeed(f"grep -F '{docs}' /etc/issue")
          appliance.succeed("grep -F 'on \\n (\\4)' /etc/issue")

      with subtest("gate-closed"):
          appliance.fail("systemctl is-active traefik.service")
          client.succeed(f"rc=0; curl -s --connect-timeout 5 http://{ip}:443/ || rc=$?; test $rc -eq 7")
          appliance.succeed("nft list chain inet appliance input | grep -F 'udp sport 67 udp dport 68 accept'")

      with subtest("identity"):
          appliance.wait_for_console_text("appliance: identity ssh-ed25519")
          key = appliance.succeed("jq -r .public_key /var/lib/appliance/identity/identity.json")
          assert key.startswith("ssh-ed25519 ")
          host_keys = appliance.succeed("cat /etc/ssh/ssh_host_*_key.pub")
          appliance.shutdown()
          appliance.start()
          appliance.wait_for_unit("multi-user.target")
          appliance.wait_for_console_text("appliance: identity ssh-ed25519")
          assert appliance.succeed("jq -r .public_key /var/lib/appliance/identity/identity.json") == key
          assert appliance.succeed("cat /etc/ssh/ssh_host_*_key.pub") == host_keys
          client.wait_until_succeeds(f"{alice} sudo -n true", timeout=120)
          client.fail(f"{bob} sudo -n true")

      with subtest("invalid"):
          invalid.wait_for_console_text("appliance: invalid parameters: version")
          invalid.wait_for_console_text("appliance-apply: there are no valid parameters")
          # The gate starts after nftables, long before the apply step.
          assert "appliance-gate: closed" in invalid.get_console_log()
          invalid.wait_until_succeeds("ip -4 -o addr show dev eth0 | grep -F 'inet 10.0.2.15/'")
          invalid.fail("systemctl is-active git-sync.service")
          invalid.fail("systemctl is-active traefik.service")
    '';
  }
)
