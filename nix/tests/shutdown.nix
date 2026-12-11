{ pkgs }:
let
  t = import ./lib.nix { inherit pkgs; };
  # The result line is: HTTP code, curl exit code, start time, end time.
  request = pkgs.writeShellApplication {
    name = "request";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
    ];
    text = ''
      start=$(date +%s.%N)
      rc=0
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 120 "$2") || rc=$?
      echo "$code $rc $start $(date +%s.%N)" > "/tmp/$1.result"
    '';
  };
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  {
    name = "appliance-shutdown";

    nodes.git = t.gitNode;
    nodes.backend = t.backendNode;
    nodes.client = t.clientNode;
    nodes.appliance = t.applianceNode {
      userData = t.gitUserData {
        hostname = "edge-1";
        extra.traefik.shutdown_timeout = "30s";
      };
    };

    testScript = t.helpers + ''
      import time

      ip = "${nodes.appliance.networking.primaryIPAddress}"

      def request(name, wait):
          client.succeed(f"systemd-run --unit {name} --property=Type=exec ${request}/bin/request {name} 'http://{ip}/?wait={wait}'")

      def result(name):
          client.wait_until_succeeds(f"test -s /tmp/{name}.result", timeout=90)
          code, rc, start, end = client.succeed(f"cat /tmp/{name}.result").split()
          return code, int(rc), float(end) - float(start)

      start_all()
      rev1 = init_repo()
      git.wait_for_unit("git-daemon.service")
      wait_applied(appliance, ip, rev1, timeout=180)
      assert appliance.succeed("systemctl show -p TimeoutStopUSec --value traefik.service").strip() == "45s"

      with subtest("clean-shutdown"):
          request("req20", "20s")
          request("req45", "45s")
          time.sleep(2)
          start = time.monotonic()
          appliance.send_monitor_command("system_powerdown")
          appliance.wait_for_shutdown()
          elapsed = time.monotonic() - start
          code20, rc20, t20 = result("req20")
          code45, rc45, t45 = result("req45")
          print(f"power off after {elapsed:.1f} s; 20 s request: {code20} {rc20} {t20:.1f} s; 45 s request: {code45} {rc45} {t45:.1f} s")
          assert (code20, rc20) == ("200", 0)
          assert code45 != "200" and rc45 != 0
          assert 28 <= t45 <= 40, t45
          assert elapsed < 50, elapsed
    '';
  }
)
