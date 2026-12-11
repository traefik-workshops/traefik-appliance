{ pkgs }:
let
  t = import ./lib.nix { inherit pkgs; };
  ip = node: node.networking.primaryIPAddress;
  # Throwaway age keys and a throwaway certificate. The build makes them, so the
  # repository holds no key. tls-<key>.sops.yaml holds the certificate and its
  # private key inline, encrypted for that key.
  fixtures =
    pkgs.runCommand "sops-fixtures"
      {
        nativeBuildInputs = [
          pkgs.age
          pkgs.openssl
          pkgs.sops
        ];
      }
      ''
        mkdir $out
        age-keygen -o good.key 2>/dev/null
        age-keygen -o other.key 2>/dev/null
        grep '^AGE-SECRET-KEY-' good.key | tr -d '\n' > $out/age-key
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
          -subj /CN=sops.example -addext subjectAltName=DNS:sops.example \
          -keyout tls.key -out $out/tls.crt 2>/dev/null
        {
          echo 'tls:'
          echo '  certificates:'
          echo '    - certFile: |'
          sed 's/^/        /' $out/tls.crt
          echo '      keyFile: |'
          sed 's/^/        /' tls.key
        } > tls.yaml
        for key in good other; do
          sops --encrypt --age "$(age-keygen -y $key.key)" --input-type yaml --output-type yaml tls.yaml \
            > $out/tls-$key.sops.yaml
        done
      '';
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  {
    name = "appliance-sops";

    nodes.git = t.gitNode;
    nodes.backend = t.backendNode;
    nodes.client = t.clientNode;
    nodes.appliance = t.applianceNode {
      userData = t.gitUserData {
        hostname = "edge-1";
        git.sops.age_key = "@AGE_KEY@";
      };
      fileSubstitutions."@AGE_KEY@" = "${fixtures}/age-key";
    };

    testScript = t.helpers + ''
      ip = "${ip nodes.appliance}"
      plain = "/etc/traefik/dynamic/tls.yaml"

      def tls(key):
          with open(f"${fixtures}/tls-{key}.sops.yaml") as f:
              return {"dynamic/tls.sops.yaml": f.read()}

      def sops_certificate():
          """Succeed only when Traefik serves the certificate of the SOPS file."""
          return f"curl -sf --max-time 5 --cacert ${fixtures}/tls.crt --resolve sops.example:443:{ip} https://sops.example/"

      def journal_has_no_key():
          # In a pipe, the status of grep does not show that journalctl worked.
          appliance.succeed("journalctl -b --no-pager > /tmp/journal.txt")
          appliance.fail("grep -F -f ${fixtures}/age-key /tmp/journal.txt")

      def reboot(machine):
          machine.shutdown()
          machine.start()
          machine.wait_for_unit("multi-user.target")

      git.start()
      backend.start()
      client.start()
      rev1 = init_repo()
      git.wait_for_unit("git-daemon.service")
      backend.wait_for_unit("whoami.service")
      appliance.start()
      wait_applied(appliance, ip, rev1, timeout=180)
      client.fail(sops_certificate())

      with subtest("sops-serves"):
          rev2 = commit(tls("good"), "certificate in a SOPS file")
          wait_applied(appliance, ip, rev2, timeout=60)
          client.succeed(sops_certificate())
          appliance.fail("test -e /etc/traefik/dynamic/tls.sops.yaml")
          assert appliance.succeed(f"stat -c '%a %U %G' {plain}").strip() == "640 root traefik"
          assert appliance.succeed("stat -c '%a %U %G' /var/lib/appliance/sops-age-key").strip() == "600 root root"
          appliance.succeed("runuser -u nobody -- cat /etc/traefik/dynamic/app.yaml")
          appliance.fail(f"runuser -u nobody -- cat {plain}")
          appliance.fail(f"runuser -u appliance-git -- cat {plain}")
          journal_has_no_key()

      with subtest("sops-other-key"):
          rev3 = commit(tls("other"), "certificate for another key")
          wait_header("X-Appliance-Config-Refused", rev3, ip, timeout=60)
          wait_state(appliance, "refused_rev", rev3)
          assert headers(ip)["x-appliance-config-revision"] == rev2
          client.succeed(sops_certificate())
          reason = "dynamic/tls.sops.yaml: the age key of the appliance cannot decrypt the file"
          assert appliance.succeed("jq -r .refused_reason /var/lib/appliance/state.json").strip() == reason
          refused_line = f"appliance-apply: refused {rev3}: {reason}"
          appliance.wait_until_succeeds(
              f"journalctl -b --no-pager > /tmp/journal.txt && grep -F '{refused_line}' /tmp/journal.txt", timeout=30
          )

      with subtest("sops-reboot"):
          reboot(appliance)
          wait_header("X-Appliance-Config-Revision", rev2, ip, timeout=120)
          assert headers(ip)["x-appliance-config-refused"] == rev3
          client.succeed(sops_certificate())
          journal_has_no_key()
    '';
  }
)
