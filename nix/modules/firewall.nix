{
  networking.firewall.enable = false;
  networking.nftables = {
    enable = true;
    tables.appliance = {
      family = "inet";
      content = ''
        chain input {
          type filter hook input priority filter; policy drop;
          iifname "lo" accept
          ct state established,related accept
          ct state invalid drop
          tcp dport 22 accept
          udp sport 67 udp dport 68 accept
          meta l4proto { icmp, ipv6-icmp } accept
          jump gate
        }

        chain gate {
          meta l4proto tcp reject with tcp reset
          drop
        }
      '';
    };
  };
}
