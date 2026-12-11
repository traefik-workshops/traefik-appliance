{ pkgs }:
let
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
in
rec {
  inherit keys;

  cloudConfig = attrs: "#cloud-config\n" + builtins.toJSON attrs + "\n";

  # Each name in fileSubstitutions is a placeholder in the user-data. The build
  # puts the content of the file in its place, so that a test can give a key
  # that a build makes.
  mkConfigDrive =
    {
      userData,
      uuid ? "11111111-2222-3333-4444-555555555555",
      fileSubstitutions ? { },
    }:
    pkgs.runCommand "config-drive.iso" { nativeBuildInputs = [ pkgs.xorriso ]; } ''
      mkdir -p cd/openstack/latest
      cp ${pkgs.writeText "user_data" userData} cd/openstack/latest/user_data
      chmod u+w cd/openstack/latest/user_data
      ${pkgs.lib.concatStrings (
        pkgs.lib.mapAttrsToList (placeholder: file: ''
          substituteInPlace cd/openstack/latest/user_data --replace-fail ${pkgs.lib.escapeShellArg placeholder} "$(cat ${file})"
        '') fileSubstitutions
      )}
      echo '{"uuid": "${uuid}", "hostname": "appliance"}' > cd/openstack/latest/meta_data.json
      xorriso -as mkisofs -quiet -o $out -V config-2 -J -R cd
    '';

  applianceNode =
    {
      userData,
      netMatch ? "Name=eth0",
      fileSubstitutions ? { },
    }:
    { config, lib, ... }:
    let
      drive = mkConfigDrive {
        userData = userData config;
        inherit fileSubstitutions;
      };
    in
    {
      imports = [ ../modules ];
      networking.hostName = lib.mkForce "";
      virtualisation.memorySize = 2048;
      virtualisation.qemu.options = [ "-drive file=${drive},media=cdrom,readonly=on" ];
      systemd.services.appliance-params.environment.APPLIANCE_NET_MATCH = netMatch;
      systemd.services.appliance-params-stored.environment.APPLIANCE_NET_MATCH = netMatch;
    };

  gitNode = {
    services.gitDaemon = {
      enable = true;
      basePath = "/srv/git";
      exportAll = true;
    };
    programs.git = {
      enable = true;
      config.safe.directory = "*";
    };
    # git daemon exits if its base path is missing when it starts.
    systemd.tmpfiles.rules = [ "d /srv/git 0755 root root -" ];
    networking.firewall.allowedTCPPorts = [ 9418 ];
  };

  backendNode = {
    systemd.services.whoami = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.whoami}/bin/whoami -port 80 -name backend";
    };
    networking.firewall.allowedTCPPorts = [ 80 ];
  };

  gitUserData =
    {
      hostname,
      git ? { },
      extra ? { },
    }:
    _:
    cloudConfig {
      inherit hostname;
      traefik_appliance = {
        version = 1;
        config = {
          source = "git";
          git = {
            url = "git://git/conf";
            period = "2s";
          }
          // git;
        };
      }
      // extra;
    };

  # Python helpers for test scripts with the nodes git, client and appliance.
  helpers = ''
    import base64

    STATIC = """
    entryPoints:
      web:
        address: ":80"
      websecure:
        address: ":443"
        http:
          tls: {}
    """

    def dynamic(extra=""):
        return f"""
    http:
      routers:
        app:
          rule: PathPrefix(`/`)
          service: backend
          middlewares: [appliance@file]
      services:
        backend:
          loadBalancer:
            servers:
              - url: http://backend
    {extra}"""

    def init_repo():
        git.succeed("mkdir -p /srv/git/conf && git -C /srv/git/conf init -q -b main")
        return commit({"static/traefik.yaml": STATIC, "dynamic/app.yaml": dynamic()}, "first")

    def commit(files, message):
        for path, text in files.items():
            data = base64.b64encode(text.encode()).decode()
            git.succeed(f"mkdir -p $(dirname /srv/git/conf/{path}) && echo {data} | base64 -d > /srv/git/conf/{path}")
        git.succeed(f"cd /srv/git/conf && git add -A && git -c user.name=t -c user.email=t@example.org commit -q -m '{message}'")
        return git.succeed("git -C /srv/git/conf rev-parse HEAD").strip()

    def headers(target, scheme="http"):
        out = client.succeed(f"curl -sk --max-time 5 -o /dev/null -D - {scheme}://{target}/")
        return {k.strip().lower(): v.strip() for k, v in (l.split(":", 1) for l in out.splitlines() if ":" in l)}

    # A sync that lands while an apply runs waits for the apply timer: 60 s after that run.
    APPLY_TIMEOUT = 120

    def wait_header(name, value, target, timeout=APPLY_TIMEOUT):
        check = f"curl -s --max-time 3 -o /dev/null -D - http://{target}/ | tr -d '\\r' | grep -ix '{name}: {value}'"
        client.wait_until_succeeds(check, timeout=timeout)

    def wait_state(machine, key, value, timeout=APPLY_TIMEOUT):
        machine.wait_until_succeeds(f"test \"$(jq -r .{key} /var/lib/appliance/state.json)\" = {value}", timeout=timeout)

    def wait_applied(machine, target, rev, timeout=APPLY_TIMEOUT):
        wait_header("X-Appliance-Config-Revision", rev, target, timeout=timeout)
        wait_state(machine, "applied", rev)
  '';

  clientNode =
    { pkgs, ... }:
    {
      environment.systemPackages = [
        pkgs.curl
        pkgs.oha
      ];
    };
}
