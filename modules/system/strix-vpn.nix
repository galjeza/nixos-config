# Route ONLY the Strix pentest sandbox's traffic through Mullvad, leaving the
# laptop (and crucially the OpenCode LLM calls, which run in the host-side strix
# process, not the sandbox) on the normal connection. Everything the *target*
# sees — nmap, curl, the browser, Caido — runs inside the sandbox container, so
# putting just the sandbox's Docker network on a Mullvad WireGuard tunnel makes
# the target see a Mullvad exit IP while OpenCode sees the real one.
#
# Shape:
#   - wg-strix: a raw Mullvad WireGuard interface with NO routes of its own
#     (table = "off"), so normal host traffic never touches it.
#   - strix-vpn: a Docker network (fixed subnet + fixed bridge name) that Strix
#     is pointed at via STRIX_DOCKER_SANDBOX_NETWORK (set by the strixvpn zsh
#     wrapper). Strix then drops its published Caido port and reaches Caido at
#     the container's bridge IP instead (see runtime/docker_client.py).
#   - strix-vpn.service: policy routing so the sandbox subnet exits via wg-strix,
#     a killswitch so a down tunnel drops traffic rather than leaking the real
#     IP, DNS forced through the tunnel, and the subnet kept on-link so the
#     host<->Caido path is NOT sent into the tunnel.
#   - strix-vpn-rotate: pick a random Mullvad server and repoint wg-strix at it;
#     the strixvpn wrapper runs it (via sudo) before each scan for a fresh IP.
#   - strix-vpn-health: a 60s watchdog that re-rotates ONLY when egress is truly
#     dead. WireGuard never fails over a dead relay — it keeps sending to the
#     same endpoint forever — so a long or `--resume`d scan loses egress with no
#     recovery (the route stays valid; packets just blackhole). The watchdog
#     detects that and rotates to a live relay. It is a NO-OP while the tunnel is
#     healthy and while no sandbox is attached, so a stealth exit IP is left put
#     and the Mullvad API isn't polled — it acts only when egress is already gone.
#
# The wg-strix private key was auto-registered with Mullvad as its own device
# ("epic puma") and lives outside the repo in ~/.config/secrets/wg-strix.key.
{ pkgs, ... }:
let
  # Mullvad-assigned address for the wg-strix device (internal 10.x, not secret).
  wgAddress = "10.162.167.29/32";
  wgPrivateKeyFile = "/home/galjeza/.config/secrets/wg-strix.key";

  subnet = "172.31.250.0/24";
  gateway = "172.31.250.1";
  bridge = "br-strixvpn";
  dockerNet = "strix-vpn";
  rtTable = "251";
  mullvadDns = "10.64.0.1";

  # Boot-time seed peer. Replaced per-scan by strix-vpn-rotate, so it only needs
  # to be a currently-valid server for wg-quick to accept the config at boot.
  seedPubkey = "GLqlOTVJCyRpJx3vgR3ykTPNJLGKNytHXu61zBWIAls="; # at-vie-wg-001
  seedEndpoint = "146.70.116.130:51820";

  rotate = pkgs.writeShellApplication {
    name = "strix-vpn-rotate";
    runtimeInputs = [
      pkgs.coreutils # shuf, cut
      pkgs.curl
      pkgs.jq
      pkgs.wireguard-tools
    ];
    text = ''
      # strix-vpn-rotate [country-code]
      # Repoint wg-strix at a random active Mullvad WireGuard relay (optionally
      # filtered to a 2-letter country code). Needs root for `wg set`; the
      # strixvpn wrapper calls it through sudo (NOPASSWD rule below).
      country="''${1:-}"
      relays=$(curl -fsS --max-time 20 https://api.mullvad.net/app/v1/relays)
      sel=$(printf '%s' "$relays" | jq -r --arg cc "$country" '
        .wireguard.relays
        | map(select(.active != false))
        | (if $cc == "" then . else map(select(.hostname[0:2] == ($cc | ascii_downcase))) end)
        | .[] | "\(.public_key)\t\(.ipv4_addr_in)\t\(.hostname)"' | shuf -n1)
      [ -n "$sel" ] || { echo "strix-vpn-rotate: no relay found" >&2; exit 1; }
      pubkey=$(printf '%s' "$sel" | cut -f1)
      epip=$(printf '%s' "$sel" | cut -f2)
      host=$(printf '%s' "$sel" | cut -f3)
      # Replace whatever peer is configured with the chosen one.
      if peers=$(wg show wg-strix peers 2>/dev/null); then
        for p in $peers; do wg set wg-strix peer "$p" remove; done
      fi
      wg set wg-strix peer "$pubkey" allowed-ips 0.0.0.0/0 \
        endpoint "$epip:51820" persistent-keepalive 25
      echo "wg-strix -> $host ($epip)"
    '';
  };
in
{
  environment.systemPackages = [
    pkgs.wireguard-tools
    rotate
  ];

  # Let NetworkManager leave wg-strix alone (wg-quick owns it).
  networking.networkmanager.unmanaged = [ "interface-name:wg-strix" ];

  # The interface itself: key + seed peer + address, but table = "off" so
  # wg-quick installs NO routes. All steering is done by strix-vpn.service.
  networking.wg-quick.interfaces.wg-strix = {
    address = [ wgAddress ];
    privateKeyFile = wgPrivateKeyFile;
    table = "off";
    peers = [
      {
        publicKey = seedPubkey;
        allowedIPs = [ "0.0.0.0/0" ];
        endpoint = seedEndpoint;
        persistentKeepalive = 25;
      }
    ];
  };

  # Rotation needs root (wg set); allow just this one command without a password.
  security.sudo.extraRules = [
    {
      users = [ "galjeza" ];
      commands = [
        {
          command = "/run/current-system/sw/bin/strix-vpn-rotate";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];

  systemd.services.strix-vpn = {
    description = "Strix sandbox VPN network + policy routing";
    after = [
      "docker.service"
      "wg-quick-wg-strix.service"
    ];
    requires = [ "docker.service" ];
    wants = [ "wg-quick-wg-strix.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.docker
      pkgs.iproute2
      pkgs.iptables
      pkgs.procps
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    # NOTE: deliberately no `set -e`. The killswitch (blackhole + ip rule) is
    # installed FIRST and unconditionally, so even if wg-strix failed to come up
    # the sandbox subnet dead-ends in table ${rtTable} instead of falling back to
    # the main table and leaking the real IP.
    script = ''
      set -u

      # 1) Docker network with a fixed subnet and a fixed bridge name (so the
      #    on-link route below can name the bridge).
      if ! docker network inspect ${dockerNet} >/dev/null 2>&1; then
        docker network create ${dockerNet} \
          --subnet ${subnet} --gateway ${gateway} \
          -o com.docker.network.bridge.name=${bridge}
      fi

      # 2) Killswitch FIRST — fail safe, not open.
      ip route flush table ${rtTable} 2>/dev/null || true
      ip route add blackhole default table ${rtTable} metric 1000
      ip route add ${subnet} dev ${bridge} table ${rtTable}
      ip rule show | grep -q "from ${subnet} lookup ${rtTable}" \
        || ip rule add from ${subnet} lookup ${rtTable} priority 1000

      # 3) The tunnel default (metric 0, so it beats the blackhole while up). If
      #    wg-strix is not up, this simply fails and the blackhole stands.
      ip route add default dev wg-strix table ${rtTable} 2>/dev/null \
        || echo "strix-vpn: wg-strix not up — sandbox subnet is killswitched" >&2

      # 4) Policy routing makes return traffic asymmetric vs the main table, so
      #    loosen reverse-path filtering on these interfaces (else it is dropped).
      sysctl -wq net.ipv4.conf.wg-strix.rp_filter=2 2>/dev/null || true
      sysctl -wq net.ipv4.conf.${bridge}.rp_filter=2 2>/dev/null || true

      # 5) Force the sandbox's DNS through the tunnel (Mullvad resolver), so
      #    lookups don't leak to the host's normal resolver. Docker's own
      #    masquerade on the bridge network already rewrites the source to the
      #    wg-strix address, so no explicit NAT rule is needed here.
      for proto in udp tcp; do
        iptables -t nat -C PREROUTING -s ${subnet} -p $proto --dport 53 \
          -j DNAT --to-destination ${mullvadDns}:53 2>/dev/null \
          || iptables -t nat -A PREROUTING -s ${subnet} -p $proto --dport 53 \
               -j DNAT --to-destination ${mullvadDns}:53
      done
    '';
    preStop = ''
      ${pkgs.iproute2}/bin/ip rule del from ${subnet} lookup ${rtTable} 2>/dev/null || true
      ${pkgs.iproute2}/bin/ip route flush table ${rtTable} 2>/dev/null || true
      for proto in udp tcp; do
        ${pkgs.iptables}/bin/iptables -t nat -D PREROUTING -s ${subnet} -p $proto --dport 53 \
          -j DNAT --to-destination ${mullvadDns}:53 2>/dev/null || true
      done
    '';
  };

  # ── Self-heal: rotate ONLY when egress is actually dead ─────────────────────
  # WireGuard silently keeps hammering a dead relay's endpoint, so a long/resumed
  # scan can lose egress mid-run with no recovery (route valid, packets blackhole;
  # DNS keeps resolving via Docker's host-side resolver, which is why it looks
  # like "egress down but DNS up"). This watchdog brings it back. It is careful
  # NOT to churn a healthy tunnel: it bails unless a sandbox is actually on the
  # bridge AND the handshake is stale, and even then only rotates once it has
  # confirmed the relay is truly unreachable — so a stable stealth exit is kept.
  systemd.services.strix-vpn-health = {
    description = "Self-heal the strix-vpn tunnel (rotate only on dead egress)";
    after = [ "strix-vpn.service" ];
    wants = [ "strix-vpn.service" ];
    path = [
      rotate
      pkgs.wireguard-tools
      pkgs.curl
      pkgs.iproute2
      pkgs.coreutils
      pkgs.gawk
    ];
    # curl → api.mullvad.net / am.i.mullvad.net is TLS; a bare systemd unit has
    # no CA bundle in its env, so point it at the system one or every probe
    # false-fails and the watchdog rotates in a loop.
    environment.SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
    serviceConfig.Type = "oneshot";
    script = ''
      set -u
      # No tunnel/peer yet (boot race, or wg-strix down) → nothing to heal.
      wg show wg-strix >/dev/null 2>&1 || exit 0
      # Only while the sandbox is in use: a veth is enslaved to the bridge. Idle
      # + dead relay is harmless, so don't rotate the exit IP for nobody.
      ip link show master ${bridge} 2>/dev/null | grep -q . || exit 0

      # Fast local check: a fresh handshake means the relay is alive. With
      # persistentKeepalive the handshake refreshes inside this window even when
      # idle, so a stale one is a strong dead-relay signal — no egress needed.
      now=$(date +%s)
      hs=$(wg show wg-strix latest-handshakes | awk '{print $2}' | sort -n | tail -1)
      if [ -n "''${hs:-}" ] && [ "$hs" -ne 0 ] && [ $(( now - hs )) -lt 180 ]; then
        exit 0
      fi

      # Stale/never handshaked. Send one packet over the tunnel (forces a WG
      # handshake) and confirm real egress. Binding to wg-strix tests the tunnel
      # itself regardless of the main routing table.
      if curl -fsS --interface wg-strix --max-time 8 \
           https://am.i.mullvad.net/json >/dev/null 2>&1; then
        exit 0
      fi
      # curl failed, but did the handshake just complete? (relay alive, API blip)
      # Ground-truth on the handshake, not on the HTTP call, before churning IP.
      sleep 2
      hs2=$(wg show wg-strix latest-handshakes | awk '{print $2}' | sort -n | tail -1)
      if [ -n "''${hs2:-}" ] && [ "$hs2" -ne 0 ] && [ $(( $(date +%s) - hs2 )) -lt 25 ]; then
        exit 0
      fi

      echo "strix-vpn-health: egress dead (handshake age $(( now - ''${hs:-0} ))s) — rotating relay" >&2
      strix-vpn-rotate
    '';
  };
  systemd.timers.strix-vpn-health = {
    description = "Probe strix-vpn egress every minute; self-heal if dead";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "60s";
    };
  };
}
