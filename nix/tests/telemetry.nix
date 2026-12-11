{ pkgs }:
let
  t = import ./lib.nix { inherit pkgs; };
  out = "/var/lib/opentelemetry-collector/out.json";
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  {
    name = "appliance-telemetry";

    nodes.git = t.gitNode;
    nodes.backend = t.backendNode;
    nodes.client = t.clientNode;
    nodes.otel = {
      services.opentelemetry-collector = {
        enable = true;
        package = pkgs.opentelemetry-collector-contrib;
        settings = {
          receivers.otlp.protocols.http.endpoint = "0.0.0.0:4318";
          exporters.file.path = out;
          service.pipelines = {
            logs = {
              receivers = [ "otlp" ];
              exporters = [ "file" ];
            };
            metrics = {
              receivers = [ "otlp" ];
              exporters = [ "file" ];
            };
          };
        };
      };
      networking.firewall.allowedTCPPorts = [ 4318 ];
    };
    nodes.appliance = t.applianceNode {
      userData = t.gitUserData {
        hostname = "edge-1";
        extra.otlp = {
          endpoint = "http://otel:4318";
          resource_attributes."deployment.environment" = "test";
        };
      };
    };

    testScript = t.helpers + ''
      ip = "${nodes.appliance.networking.primaryIPAddress}"

      start_all()
      otel.wait_for_unit("opentelemetry-collector.service")
      rev1 = init_repo()
      git.wait_for_unit("git-daemon.service")
      wait_applied(appliance, ip, rev1, timeout=180)

      with subtest("otlp"):
          client.succeed(f"for i in $(seq 1 20); do curl -sf -o /dev/null http://{ip}/telemetry-test; done")
          otel.wait_until_succeeds("grep -q telemetry-test ${out}", timeout=60)
          otel.wait_until_succeeds("grep -qiE '\"name\":\"[^\"]*entrypoint' ${out}", timeout=60)
          otel.succeed("grep -q deployment.environment ${out}")
    '';
  }
)
