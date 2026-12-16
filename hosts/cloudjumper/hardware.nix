{ lib, modulesPath, ... }:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    ./disks.nix
  ];

  boot.initrd.availableKernelModules = [
    "virtio_pci"
    "virtio_blk"
    "virtio_scsi"
    "virtio_net"
  ];

  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true;
    configurationLimit = 4;
    # devices: set by disko from the EF02 partition in disks.nix
  };

  zramSwap.enable = true;

  # ext-v6only1 is IPv6-only with dhcpv6-stateful addressing (no SLAAC): the
  # router advertisement carries the M flag and the address comes from DHCPv6.
  networking = {
    useDHCP = false;
    useNetworkd = true;
    domain = "";
    # The OpenStack security group is the firewall, as on the OCI hosts.
    firewall.enable = lib.mkForce false;
    # nameservers: set by the dns64 role.
  };

  systemd.network = {
    enable = true;
    networks."10-uplink" = {
      matchConfig.Name = "en* eth*";
      networkConfig = {
        DHCP = "ipv6";
        IPv6AcceptRA = true;
        LinkLocalAddressing = "ipv6";
      };
      # Don't wait for the RA's M flag to decide; the subnet is stateful.
      dhcpV6Config = {
        WithoutRA = "solicit";
        # Infomaniak's resolvers don't do DNS64; mixing them in would make
        # IPv4-only names unreachable at random.
        UseDNS = false;
      };
      ipv6AcceptRAConfig.UseDNS = false;
      linkConfig.RequiredForOnline = "routable";
    };
  };

  # Publish container ports over IPv6 in the kernel (ip6tables DNAT) instead of
  # through docker-proxy, so containers see the real IPv6 client address. Pairs
  # with yoyozbi.pangolin.ipv6Subnet on the compose network.
  virtualisation.docker.daemon.settings = {
    userland-proxy = false;
    ip6tables = true;
  };

  # IPv6 clients reach Pangolin directly; IPv4 clients come in through tiny1
  # (DNAT, real source address kept). IPv4 egress goes through public NAT64
  # gateways instead (role dns64).
  yoyozbi.pangolin.ipv6Subnet = "fd31:7a6e:9f00::/64";
  # Push monitor "IPv4 egress (cloudjumper via NAT64)" in hosts/tiny2/services.nix.
  yoyozbi.dns64.egressPush.enable = true;

  sops = {
    defaultSopsFile = ./cloudjumper-sec.yml;
    secrets = {
      pangolin-server-secret = { };
      crowdsec-bouncer-key = { };
    };
  };
}
