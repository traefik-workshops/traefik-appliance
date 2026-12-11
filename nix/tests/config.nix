{ pkgs }:
let
  t = import ./lib.nix { inherit pkgs; };
  ip = node: node.networking.primaryIPAddress;
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  {
    name = "appliance-config";

    nodes.git = t.gitNode;
    nodes.backend = t.backendNode;
    nodes.client = t.clientNode;
    nodes.appliance = t.applianceNode { userData = t.gitUserData { hostname = "edge-1"; }; };
    nodes.late = t.applianceNode { userData = t.gitUserData { hostname = "edge-2"; }; };

    testScript = t.helpers + ''
      import json

      ip = "${ip nodes.appliance}"
      late_ip = "${ip nodes.late}"

      def extra(value):
          return {"dynamic/extra/more.yaml": f"http:\n  middlewares:\n    extra:\n      headers:\n        customResponseHeaders:\n          X-Extra: {value}\n"}

      def main_pid():
          return appliance.succeed("systemctl show -p MainPID --value traefik.service").strip()

      def load(name, requests=2000, options=""):
          client.succeed(f"systemd-run --unit {name} --property=Type=exec sh -c '${pkgs.oha}/bin/oha -n {requests} -q 100 {options} --no-tui --output-format json http://{ip}/ > /tmp/{name}.json'")

      def load_result(name):
          client.wait_until_succeeds(f"! systemctl is-active {name}.service", timeout=120)
          result = json.loads(client.succeed(f"cat /tmp/{name}.json"))
          print(name, json.dumps({k: result.get(k) for k in ("summary", "statusCodeDistribution", "errorDistribution")}))
          return result

      def assert_no_failure(result):
          assert result["errorDistribution"] == {}, result["errorDistribution"]
          assert list(result["statusCodeDistribution"]) == ["200"], result["statusCodeDistribution"]

      def connection_refused(target):
          client.succeed(f"rc=0; curl -s --connect-timeout 5 http://{target}/ || rc=$?; test $rc -eq 7")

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

      with subtest("serve"):
          wait_applied(appliance, ip, rev1, timeout=180)
          h = headers(ip)
          assert h["x-appliance-node"] == "edge-1", h
          assert "x-appliance-config-pending" not in h, h
          assert headers(ip, scheme="https")["x-appliance-config-revision"] == rev1
          appliance.succeed("systemctl is-active appliance-apply.timer")
          for unit in ("appliance-apply", "appliance-apply-boot"):
              assert appliance.succeed(f"systemctl show -p ProtectSystem --value {unit}.service").strip() == "strict"
          pid = main_pid()
          # /etc/traefik links to live, and an absolute link resolves outside the Traefik namespace.
          appliance.succeed(f"test -r /proc/{pid}/root/var/lib/appliance/live/traefik.yaml")
          appliance.fail(f"test -e /proc/{pid}/root/var/lib/cloud")
          root_options = appliance.succeed(f"awk '$5 == \"/\" {{print $6}}' /proc/{pid}/mountinfo").split()
          assert "noexec" in root_options[-1].split(","), root_options
          status, out = appliance.execute(f"nsenter -t {pid} -m ${pkgs.coreutils}/bin/true 2>&1")
          assert status == 126 and "Permission denied" in out, (status, out)

      with subtest("dynamic-change"):
          pid = main_pid()
          load("oha-keepalive")
          load("oha-new-conn", options="--disable-keepalive")
          rev2 = commit(extra("one"), "dynamic")
          wait_applied(appliance, ip, rev2, timeout=60)
          assert_no_failure(load_result("oha-keepalive"))
          assert_no_failure(load_result("oha-new-conn"))
          assert main_pid() == pid

      with subtest("bad-commit"):
          rev3 = commit({"dynamic/app.yaml": "http:\n  routers: [\n"}, "invalid yaml")
          wait_header("X-Appliance-Config-Refused", rev3, ip, timeout=60)
          wait_state(appliance, "refused_rev", rev3)
          assert headers(ip)["x-appliance-config-revision"] == rev2
          rev3b = commit({"dynamic/app.yaml": dynamic().replace("rule: PathPrefix", "unknownKey: x\n      rule: PathPrefix")}, "unknown key")
          wait_state(appliance, "processed", rev3b)
          # Traefik reads the result after the state is saved.
          client.wait_until_succeeds(
              f"curl -s --max-time 3 -o /dev/null -D - http://{ip}/ | tr -d '\\r' | grep -iE '^X-Appliance-Config-(Revision|Refused): {rev3b}$'",
              timeout=30,
          )
          h = headers(ip)
          print("unknown key result:", h)
          assert h["x-appliance-config-revision"] in (rev2, rev3b)
          assert (h["x-appliance-config-revision"] == rev3b) != (h.get("x-appliance-config-refused") == rev3b)
          good = commit({"dynamic/app.yaml": dynamic()}, "fix")
          wait_applied(appliance, ip, good, timeout=60)

      with subtest("gate"):
          appliance.succeed("systemctl kill -s STOP traefik.service")
          client.wait_until_succeeds(f"rc=0; curl -s --connect-timeout 2 http://{ip}/ || rc=$?; test $rc -eq 7", timeout=20)
          appliance.succeed("systemctl kill -s CONT traefik.service")
          client.wait_until_succeeds(f"curl -sf --max-time 3 http://{ip}/", timeout=20)
          appliance.succeed("systemctl stop appliance-gate.service")
          connection_refused(ip)
          appliance.succeed("systemctl start appliance-gate.service")
          client.wait_until_succeeds(f"curl -sf --max-time 3 http://{ip}/", timeout=20)
          assert appliance.succeed("systemctl show -p StartLimitIntervalUSec --value appliance-gate.service").strip() == "0"
          appliance.succeed("systemctl reload nftables.service")
          appliance.wait_until_succeeds("nft list chain inet appliance gate | grep -qw accept", timeout=10)
          client.succeed(f"curl -sf --max-time 3 http://{ip}/")

      with subtest("static-change"):
          pid = main_pid()
          rev4 = commit({"static/traefik.yaml": STATIC + "global:\n  checkNewVersion: false\n"}, "static")
          wait_header("X-Appliance-Config-Pending", rev4, ip, timeout=60)
          wait_state(appliance, "pending", rev4)
          assert headers(ip)["x-appliance-config-revision"] == good
          assert main_pid() == pid
          rev5 = commit(extra("two"), "dynamic after static")
          wait_header("X-Appliance-Config-Pending", rev5, ip, timeout=60)
          wait_state(appliance, "pending", rev5)
          assert headers(ip)["x-appliance-config-revision"] == good
          reboot(appliance)
          wait_header("X-Appliance-Config-Revision", good, ip, timeout=120)
          assert headers(ip)["x-appliance-config-pending"] == rev5

      with subtest("first-boot-git-late"):
          git.succeed("systemctl stop git-daemon.service")
          late.start()
          late.wait_for_unit("multi-user.target")
          late.wait_until_succeeds("systemctl is-active appliance-gate.service")
          late.fail("systemctl is-active traefik.service")
          connection_refused(late_ip)
          git.succeed("systemctl start git-daemon.service")
          wait_applied(late, late_ip, rev5, timeout=30)
          h = headers(late_ip)
          assert "x-appliance-config-pending" not in h, h
          assert h["x-appliance-node"] == "edge-2", h
          late.shutdown()

      with subtest("revert-static"):
          rev6 = commit({"static/traefik.yaml": STATIC}, "revert static")
          wait_applied(appliance, ip, rev6, timeout=60)
          assert "x-appliance-config-pending" not in headers(ip)

      with subtest("git-down"):
          git.succeed("systemctl stop git-daemon.service")
          reboot(appliance)
          wait_header("X-Appliance-Config-Revision", rev6, ip, timeout=120)
          git.succeed("systemctl start git-daemon.service")

      with subtest("boot-after-bad-commit"):
          rev7 = commit({"dynamic/app.yaml": "http:\n  routers: [\n"}, "invalid again")
          wait_header("X-Appliance-Config-Refused", rev7, ip, timeout=60)
          wait_state(appliance, "refused_rev", rev7)
          reboot(appliance)
          wait_header("X-Appliance-Config-Revision", rev6, ip, timeout=120)
          assert headers(ip)["x-appliance-config-refused"] == rev7

      with subtest("appliance-file-first"):
          # The text check does not see this name. Traefik keeps the first definition.
          own = "http:\n  middlewares:\n    appli{{/* */}}ance:\n      headers:\n        customResponseHeaders:\n          X-Appliance-Node: author\n"
          rev8 = commit({"dynamic/app.yaml": dynamic(), "dynamic/0-own.yaml": own}, "own appliance middleware")
          wait_applied(appliance, ip, rev8, timeout=60)
          assert headers(ip)["x-appliance-node"] == "edge-1"
    '';
  }
)
