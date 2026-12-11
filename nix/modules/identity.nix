{ pkgs, ... }:
{
  systemd.services.appliance-identity = {
    description = "Make the key pair of this VM";
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.openssh
      pkgs.jq
      pkgs.coreutils
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      StandardOutput = "journal+console";
    };
    script = ''
      dir=/var/lib/appliance/identity
      record=$dir/identity.json
      uuid=$(cat /sys/class/dmi/id/product_uuid 2>/dev/null || echo unknown)
      if [ ! -f "$record" ] || [ "$(jq -r .vm_uuid "$record")" != "$uuid" ]; then
        rm -rf "$dir.new"
        mkdir -m 0700 "$dir.new"
        ssh-keygen -q -t ed25519 -N "" -C "appliance" -f "$dir.new/id_ed25519"
        jq -n --arg key "$(cat "$dir.new/id_ed25519.pub")" --arg uuid "$uuid" \
          --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
          '{public_key: $key, vm_uuid: $uuid, created: $created}' > "$dir.new/identity.json"
        rm -rf "$dir"
        mv "$dir.new" "$dir"
      fi
      echo "appliance: identity $(jq -r .public_key "$record")"
    '';
  };
}
