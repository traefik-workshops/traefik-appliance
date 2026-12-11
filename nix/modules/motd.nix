# The login messages: the message of the day after an SSH login, and the
# console text before the login prompt.
{ config, lib, ... }:
let
  cfg = config.appliance;
  logo = lib.removeSuffix "\n" (builtins.readFile ./logo.txt);
  # agetty reads a backslash in /etc/issue as the start of an escape.
  consoleLogo = lib.replaceStrings [ "\\" ] [ "\\\\" ] logo;
in
{
  options.appliance.docsUrl = lib.mkOption {
    type = lib.types.str;
    default = "https://github.com/traefik-workshops/traefik-appliance/tree/main/docs";
    description = "The documentation link that the login messages show.";
  };

  config = {
    users.motd = ''
      ${logo}

        Traefik appliance ${cfg.version}
        Documentation: ${cfg.docsUrl}

    '';

    # agetty replaces \n with the host name and \4 with the IPv4 address.
    environment.etc.issue.text = ''

      ${consoleLogo}

        Traefik appliance ${cfg.version} on \n (\4)
        Documentation: ${cfg.docsUrl}

    '';
  };
}
