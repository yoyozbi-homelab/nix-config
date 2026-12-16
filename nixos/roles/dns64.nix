# IPv4 egress for an IPv6-only host through nat64.net's public NAT64 gateways.
#
# Their DNS64 servers answer AAAA queries for IPv4-only names (GitHub, ghcr.io)
# with an address inside one of their NAT64 prefixes, so nothing on this host
# needs an IPv4 route. Names with a real AAAA are reached directly. IPv4
# address literals don't work: only DNS names are translated.
#
# No local DNS64 (unbound) or tayga: tayga would need a public IPv4 here, and
# https://nat64.net/tos wants traffic to follow the gateway picked by their
# DNS64 servers rather than a hardcoded prefix. The service is free and comes
# without any availability promise, hence the egressPush check.
#
# Every resolver must be a DNS64 one, so the host's uplink must not also pick
# up servers from DHCPv6 or router advertisements (UseDNS = false).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.yoyozbi.dns64;

  # Pushes down with the curl error rather than staying silent, so Kuma shows
  # why; a push that never arrives (host or DNS down) alerts as a missed push.
  egressCheck = pkgs.writeShellApplication {
    name = "nat64-egress-check";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      if out=$(curl -6 -sS -o /dev/null -m 15 -w '%{http_code}' ${lib.escapeShellArg cfg.egressPush.target} 2>&1); then
        status=up msg="IPv4 egress via NAT64: HTTP $out"
      else
        status=down msg="no IPv4 egress via NAT64: $out"
      fi
      token=$(<"$CREDENTIALS_DIRECTORY/token")
      curl -fsS --retry 3 -o /dev/null -G \
        --data-urlencode "status=$status" --data-urlencode "msg=$msg" \
        ${lib.escapeShellArg cfg.egressPush.kumaUrl}/api/push/"$token"
    '';
  };
in
{
  options.yoyozbi.dns64 = with lib; {
    servers = mkOption {
      type = types.listOf types.str;
      default = [
        "2a01:4f8:c2c:123f::1" # Nuremberg
        "2a00:1098:2b::1" # Amsterdam
        "2a00:1098:2c::1" # London
      ];
      description = "DNS64 resolvers, the only DNS servers of the host.";
    };
    egressPush = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Every minute, check that an IPv4-only site is reachable and report it
          to an Uptime Kuma push monitor. Needs the sops secret
          `kuma-push-token-relay-egress` (the monitor's push token).
        '';
      };
      kumaUrl = mkOption {
        type = types.str;
        default = "https://status.yohanzbinden.ch";
        description = "Uptime Kuma base URL; has an AAAA, so it works without NAT64.";
      };
      target = mkOption {
        type = types.str;
        default = "https://github.com";
        description = "URL of a site without AAAA records.";
      };
    };
  };

  config = lib.mkMerge [
    { networking.nameservers = cfg.servers; }

    (lib.mkIf cfg.egressPush.enable {
      sops.secrets.kuma-push-token-relay-egress = { };

      systemd.services.nat64-egress-check = {
        description = "Report IPv4 egress through NAT64 to Uptime Kuma";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe egressCheck;
          DynamicUser = true;
          LoadCredential = "token:${config.sops.secrets.kuma-push-token-relay-egress.path}";
        };
      };
      systemd.timers.nat64-egress-check = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2min";
          OnUnitActiveSec = "1min";
        };
      };
    })
  ];
}
