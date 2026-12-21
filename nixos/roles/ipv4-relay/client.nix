# IPv4 relay, client side (the IPv6-only host). See common.nix.
# Requires a sops secret named wg-relay-key (a `wg genkey` private key) and
# systemd-networkd (networking.useNetworkd).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.yoyozbi.ipv4Relay;
  server = config.networking.yoyozbi.hosts.${cfg.server};

  # Remember which connections came in through the tunnel, and send only their
  # replies back into it. The mark is not put on packets arriving from the
  # tunnel: those must be routed to the container, not through replyTable.
  # Marking every packet rather than only new connections lets long-lived
  # flows (WireGuard sites) recover when this is loaded under them.
  # Own table, see server.nix for why not `networking.nftables`.
  ruleset = pkgs.writeText "ipv4-relay-replies.nft" ''
    table ip ipv4relay {}
    delete table ip ipv4relay

    table ip ipv4relay {
      chain prerouting {
        type filter hook prerouting priority mangle; policy accept;
        iifname "${cfg.interface}" ct mark set ${toString cfg.replyMark} accept
        ct mark ${toString cfg.replyMark} meta mark set ct mark
      }
    }
  '';
in
{
  imports = [ ./common.nix ];

  # networkd brings the tunnel up itself; `wg show` is for debugging.
  environment.systemPackages = [ pkgs.wireguard-tools ];

  assertions = [
    {
      assertion = config.sops.secrets ? wg-relay-key;
      message = "The ipv4-relay/client role requires a sops secret named `wg-relay-key`.";
    }
    {
      assertion = server.externalIpv6 != null;
      message = "ipv4-relay/client: set externalIpv6 in hosts/${cfg.server}/host.toml [network].";
    }
    {
      assertion = !(lib.hasPrefix "TODO" cfg.serverPublicKey);
      message = "yoyozbi.ipv4Relay.serverPublicKey is not set (see nixos/roles/ipv4-relay/common.nix).";
    }
    {
      assertion = config.systemd.network.enable;
      message = "ipv4-relay/client requires systemd-networkd.";
    }
  ];

  # networkd reads the key itself.
  sops.secrets.wg-relay-key = {
    owner = "systemd-network";
    group = "systemd-network";
    mode = "0400";
    restartUnits = [ "systemd-networkd.service" ];
  };

  # Relayed packets have internet source addresses and the main table has no
  # IPv4 default route, so even loose reverse path filtering drops them all.
  # networkd's IPv4ReversePathFilter=no below did not take: the interface kept
  # the rp_filter=2 that systemd's sysctl.d glob gave it at creation. A named
  # key wins over that glob, and udev applies it whenever the link is created.
  boot.kernel.sysctl."net.ipv4.conf.${cfg.interface}.rp_filter" = 0;

  systemd.services.ipv4-relay-replies = {
    description = "IPv4 relay: route replies to relayed clients through ${cfg.interface}";
    wantedBy = [ "multi-user.target" ];
    before = [ "network-pre.target" ];
    wants = [ "network-pre.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.nftables}/bin/nft -f ${ruleset}";
      ExecStop = "${pkgs.nftables}/bin/nft delete table ip ipv4relay";
    };
  };

  systemd.network.netdevs."50-${cfg.interface}" = {
    netdevConfig = {
      Kind = "wireguard";
      Name = cfg.interface;
      MTUBytes = toString cfg.mtu;
    };
    wireguardConfig.PrivateKeyFile = config.sops.secrets.wg-relay-key.path;
    wireguardPeers = [
      {
        PublicKey = cfg.serverPublicKey;
        Endpoint = "[${server.externalIpv6}]:${toString cfg.port}";
        # Cryptokey routing only; the kernel routes come from the network unit
        # below (networkd adds no routes for AllowedIPs by default).
        AllowedIPs = [ "0.0.0.0/0" ];
        # We dial out, so keep the server's stateful firewall (OCI) open.
        PersistentKeepalive = 25;
      }
    ];
  };

  systemd.network.networks."50-${cfg.interface}" = {
    matchConfig.Name = cfg.interface;
    address = [ "${cfg.clientAddr}/${toString cfg.prefixLength}" ];
    networkConfig = {
      LinkLocalAddressing = "no";
      # Relayed packets have internet source addresses, which the main table
      # has no route to; even the loose reverse path filter would drop them.
      IPv4ReversePathFilter = "no";
    };
    # Deliberately no default route in the main table: without one, IPv4
    # egress fails at once and programs use IPv6 (see the dns64 role).
    routes = [
      {
        Destination = "0.0.0.0/0";
        Table = cfg.replyTable;
      }
    ];
    routingPolicyRules = [
      {
        Family = "ipv4";
        FirewallMark = cfg.replyMark;
        Table = cfg.replyTable;
      }
    ];
    # The host must come up (and stay deployable) even if the relay is down.
    linkConfig.RequiredForOnline = "no";
  };
}
