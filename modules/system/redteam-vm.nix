# redteam-vm — a disposable, egress-locked NixOS attack VM.
#
# PURPOSE (adversary-emulation red team opsec, solo operator):
#   - Your real host and identity NEVER touch the target. The VM has its own
#     neutral identity and its ONLY route to the internet is a WireGuard tunnel.
#   - Egress is FAIL-CLOSED: if the tunnel is down, nothing leaves (killswitch is
#     a default-drop OUTPUT chain applied at boot, before any service starts).
#   - NO IPv6 anywhere, so the v4-only killswitch can't be bypassed over v6
#     (the classic VPN leak).
#   - Loot/engagement data lives on a host-side *encrypted* directory shared into
#     the guest at /loot — never on the VM's disposable disk, and destroyable by
#     wiping that one host directory per the engagement's data-handling clause.
#   - The tunnel config is NOT in this repo. It's read at runtime from a host
#     directory shared read-only into the guest, so you swap relays/identities
#     per operation and the repo carries no attribution.
#
# This is the *operating environment*, not a toolkit. It is deliberately
# tool-agnostic: bring your own (quiet) tradecraft. Loud automated scanning
# (rotating IPs, bulk nmap) defeats the purpose of adversary emulation — the
# anomaly IS the tell — so nothing like that is wired in here.
#
# BUILD / RUN (see the module's companion notes):
#   nixos-rebuild build-vm --flake ~/nixos-config#redteam-vm
#   ./result/bin/run-ops-vm            # headless (no GUI window); SSH in instead
#   ssh -p 2222 operator@localhost     # host:2222 -> guest:22  (pw: operator)
# The `vm` zsh alias does build+boot(background)+ssh in one shot — see zsh.nix.
# RESET to a clean box:  rm -f ops.qcow2   (the writable overlay in your cwd)
#
# HOST-SIDE PREREQUISITES (create once; keep on an encrypted volume):
#   mkdir -p ~/.config/redteam/secrets ~/ops/current
#   # drop a wg-quick config named wg0.conf into the secrets dir:
#   #   ~/.config/redteam/secrets/wg0.conf   (Interface + Peer, DNS = 10.64.0.1)
#   # Strix -> OpenCode, mirrored from the laptop so the agent works out of the box:
#   #   ~/.config/redteam/secrets/strix-cli-config.json  (copy of ~/.strix/cli-config.json)
#   #   ~/.config/redteam/secrets/env   (one line: export OPENCODE_API_KEY=...)
#   # ~/ops/current is your per-engagement loot dir (rotate/encrypt/shred it).
#
# This config is a VM ONLY — it imports the qemu-vm profile directly so it
# evaluates and builds without a hardware-configuration.nix. It is intentionally
# NOT in the `hosts` list in flake.nix (that recipe drags in the desktop
# common.nix + home-manager); it's wired up as its own nixosConfigurations entry.
{
  config,
  pkgs,
  lib,
  modulesPath,
  ...
}:
let
  # Opt-in exit rotation. Rotation beats per-IP rate limits (case 1); it is NOT
  # for stealth ops, where a stable exit is correct.
  rotateInterval = "10min"; # cadence while the auto-rotate timer is running

  # Rotation pool: European Mullvad countries (keeps latency sane vs worldwide).
  # `vpnrotate <cc>` overrides to a single country per run. Codes with no active
  # relay are simply skipped, so an over-broad list is harmless — trim/extend it.
  europeanCodes = [
    "al"
    "at"
    "be"
    "bg"
    "hr"
    "cz"
    "dk"
    "ee"
    "fi"
    "fr"
    "de"
    "gr"
    "hu"
    "ie"
    "it"
    "nl"
    "no"
    "pl"
    "pt"
    "ro"
    "rs"
    "sk"
    "si"
    "es"
    "se"
    "ch"
    "gb"
    "ua"
  ];
  euJson = builtins.toJSON europeanCodes;

  # Repoint wg0 at a fresh Mullvad relay (mirrors the host's strix-vpn-rotate).
  vpnRotate = pkgs.writeShellApplication {
    name = "vpn-rotate";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
      pkgs.wireguard-tools
    ];
    text = ''
      # vpn-rotate [country-code] — swap wg0's peer for a new Mullvad exit IP.
      # No arg: a random relay from the European pool. Arg: that one country.
      # Fetches the relay list over the CURRENT tunnel BEFORE swapping, so no
      # chicken-and-egg. The killswitch stays up across the swap: no leak.
      country="''${1:-}"
      relays=$(curl -fsS --max-time 20 https://api.mullvad.net/app/v1/relays)
      sel=$(printf '%s' "$relays" | jq -r --arg cc "$country" --argjson eu '${euJson}' '
        .wireguard.relays | map(select(.active != false))
        | (if $cc != "" then map(select(.hostname[0:2] == ($cc | ascii_downcase)))
           else map(select(.hostname[0:2] | IN($eu[]))) end)
        | .[] | "\(.public_key)\t\(.ipv4_addr_in)\t\(.hostname)"' | shuf -n1)
      [ -n "$sel" ] || { echo "vpn-rotate: no relay found (country='$country')" >&2; exit 1; }
      pubkey=$(printf '%s' "$sel" | cut -f1)
      epip=$(printf '%s' "$sel" | cut -f2)
      host=$(printf '%s' "$sel" | cut -f3)
      for p in $(wg show wg0 peers 2>/dev/null || true); do wg set wg0 peer "$p" remove; done
      wg set wg0 peer "$pubkey" allowed-ips 0.0.0.0/0 \
        endpoint "$epip:51820" persistent-keepalive 25
      echo "wg0 -> $host ($epip)"
    '';
  };
in
{
  imports = [ "${modulesPath}/virtualisation/qemu-vm.nix" ];

  # ── Identity scrub ──────────────────────────────────────────────────────────
  # Neutral hostname: it leaks on the wire (DHCP option 12, SMB, mDNS...). On a
  # real engagement set this to something that BLENDS with the target estate
  # (e.g. a Windows-style "DESKTOP-7F3K2P"); "ops" is just a safe placeholder.
  networking.hostName = "ops";
  networking.domain = "";
  time.timeZone = "UTC"; # don't leak your real locale/offset
  i18n.defaultLocale = "en_US.UTF-8";

  # Your host terminal is `foot`, so your interactive shell exports TERM=foot and
  # ssh forwards that value into the guest. This lean image ships no `foot`
  # terminfo entry, so ncurses apps (zellij, strix, nvim) can't resolve the
  # terminal's capabilities and fall back to a monochrome profile — the symptom
  # being strix's subagent status rendering all-white instead of green/red. Ship
  # the full terminfo DB so the guest recognises foot (and kitty/alacritty/etc.).
  environment.enableAllTerminfo = true;

  # foot's terminfo advertises 256 colors, which covers strix/zellij/nvim. But
  # 24-bit truecolor is signalled by $COLORTERM, and ssh does NOT forward it — so
  # it's lost at the guest boundary and truecolor themes quantize to 256. This
  # box is only ever reached over ssh from foot (which IS truecolor), so declaring
  # it here is accurate and gives full 24-bit without depending on ssh env passing.
  environment.variables.COLORTERM = "truecolor";

  # A throwaway operator account (no personal keys, no personal git identity).
  users.mutableUsers = false;
  users.users.operator = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "docker"
    ];
    initialPassword = "operator"; # disposable VM; change if you expose SSH
  };
  security.sudo.wheelNeedsPassword = false;

  # Autologin on the QEMU console so the box is usable immediately.
  services.getty.autologinUser = "operator";

  # ── Disposability ───────────────────────────────────────────────────────────
  # The root overlay (ops.qcow2 in your cwd) is the disposable unit: delete it to
  # reset the whole box. /home persists on that overlay so a `uv tool install
  # strix-agent` and your editor state survive reboots *within* an engagement;
  # loot still belongs in /loot (the encrypted host share). /tmp stays in RAM.
  boot.tmp.useTmpfs = true;

  # ── Shared host dirs (secrets in, loot out) ─────────────────────────────────
  # 9p shares: the WG config/keys stay on the HOST (never in the Nix store or the
  # image); loot lands in a host dir you keep encrypted and shred after the op.
  virtualisation.sharedDirectories = {
    secrets = {
      source = "/home/galjeza/.config/redteam/secrets";
      target = "/run/ops-secrets";
    };
    loot = {
      source = "/home/galjeza/ops/current";
      target = "/loot";
      writable = true; # the VM writes findings here (default is read-only!)
    };
    # Your own scripts/tooling: edit on the host in ~/ops/tools OR in the VM at
    # /tools — writable both ways, live-synced. Egresses via the tunnel.
    tools = {
      source = "/home/galjeza/ops/tools";
      target = "/tools";
      writable = true;
    };
  };

  # ── No IPv6, anywhere ───────────────────────────────────────────────────────
  networking.enableIPv6 = false;
  boot.kernel.sysctl = {
    "net.ipv6.conf.all.disable_ipv6" = 1;
    "net.ipv6.conf.default.disable_ipv6" = 1;
  };

  # ── DNS forced to the tunnel resolver ───────────────────────────────────────
  # Point at Mullvad's in-tunnel resolver and DON'T let DHCP install the QEMU
  # user-net resolver (10.0.2.3), which is reachable on the raw NIC and would
  # leak lookups to the host. The killswitch also drops :53 on eth0 as a backstop.
  networking.nameservers = [ "10.64.0.1" ];
  services.resolved.enable = false;
  networking.dhcpcd.extraConfig = "nohook resolv.conf";

  # ── Fail-closed egress killswitch ───────────────────────────────────────────
  # Declarative nftables table, applied at boot BEFORE services. Default policy
  # is drop: the ONLY ways out are loopback, the wg0 tunnel, and UDP on eth0
  # (the WireGuard handshake + DHCP — everything else routes via wg0). If wg0 is
  # down there is simply no path out. DNS on the raw NIC is dropped explicitly.
  networking.firewall.enable = true; # inbound default-drop (NixOS default)
  networking.nftables.enable = true;
  networking.nftables.tables.killswitch = {
    family = "inet";
    content = ''
      chain output {
        type filter hook output priority 0; policy drop;

        oifname "lo" accept
        ct state established,related accept

        # Anything that made it onto the tunnel is fine.
        oifname "wg0" accept

        # Raw NIC: never let DNS out here (would hit the host resolver).
        oifname "eth0" udp dport 53 drop
        oifname "eth0" tcp dport 53 drop

        # Raw NIC: permit UDP only. In practice that's just the WireGuard
        # handshake and DHCP — application traffic has its default route via
        # wg0, so it never egresses eth0. TCP/other on eth0 is dropped.
        oifname "eth0" meta l4proto udp accept

        # Host -> Docker containers. 172.16/12 is Docker's bridge address range,
        # NOT a Strix thing; on this box the only containers are Strix's sandbox,
        # e.g. the agent reaching its Caido proxy container.
        ip daddr 172.16.0.0/12 accept

        counter drop
      }

      # Forwarded traffic = Docker container egress (generic; on this box that's
      # Strix's sandbox). Separate chain because container->internet traffic hits
      # the forward hook, not output — so the output killswitch above doesn't
      # cover it. Same fail-closed rule: it leaves via the tunnel or not at all,
      # so a down wg0 can't leak a scan.
      chain forward {
        type filter hook forward priority 0; policy drop;
        ct state established,related accept
        oifname "wg0" accept
        counter drop
      }
    '';
  };

  # ── WireGuard bring-up (from the shared, out-of-repo config) ─────────────────
  # wg-quick reads /run/ops-secrets/wg0.conf (interface name wg0). It owns the
  # default route via wg0 and the endpoint carve-out via the DHCP gateway. The
  # killswitch above stands whether or not this succeeds, so a failed/missing
  # tunnel means no egress, never a leak.
  systemd.services.redteam-vpn = {
    description = "Red-team VM WireGuard egress (fail-closed)";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.wireguard-tools
      pkgs.iproute2
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.wireguard-tools}/bin/wg-quick up /run/ops-secrets/wg0.conf";
      # Force PersistentKeepalive on every wg0 peer after bring-up. Without it,
      # QEMU user-mode NAT drops the tunnel's UDP mapping during any lull, so the
      # tunnel silently dies — and because DNS is pinned to the in-tunnel resolver
      # (10.64.0.1), the first symptom is "Temporary failure in name resolution"
      # and Strix loses the LLM. Mullvad's wg-quick configs often omit keepalive,
      # so set it here rather than depend on the out-of-repo wg0.conf. (vpn-rotate
      # already sets it on any relay it switches to, so this only covers the seed
      # peer from the conf.)
      ExecStartPost = "${pkgs.writeShellScript "wg0-keepalive" ''
        for p in $(${pkgs.wireguard-tools}/bin/wg show wg0 peers); do
          ${pkgs.wireguard-tools}/bin/wg set wg0 peer "$p" persistent-keepalive 25
        done
      ''}";
      ExecStop = "${pkgs.wireguard-tools}/bin/wg-quick down /run/ops-secrets/wg0.conf";
    };
  };

  # ── Exit rotation (opt-in; for rate-limit / case-1 work, NOT stealth) ────────
  # Manual: `vpnrotate [cc]`. Auto: `rotateon` / `rotateoff` toggle the timer.
  # Rotating the whole-VM exit resets per-IP rate limits but BREAKS any stateful
  # session/C2 on each swap — so use it for stateless scanning, not emulation.
  systemd.services.vpn-rotate = {
    description = "Rotate the Mullvad exit relay (wg0)";
    after = [ "redteam-vpn.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${vpnRotate}/bin/vpn-rotate";
    };
  };
  systemd.timers.vpn-rotate = {
    description = "Auto-rotate the Mullvad exit every ${rotateInterval}";
    # Deliberately NOT wantedBy any target — opt-in, started at runtime so the
    # default (stealth) stays on a stable exit.
    timerConfig = {
      OnActiveSec = rotateInterval;
      OnUnitActiveSec = rotateInterval;
    };
  };

  # A one-shot confirmation you can run before operating: proves the box egresses
  # via the tunnel (and nothing else can). Mirrors the strixvpn preflight.
  environment.systemPackages = with pkgs; [
    vpnRotate # `vpn-rotate [cc]` — swap to a fresh Mullvad exit (alias: `vpnrotate`)
    # --- housekeeping / confirmation ---
    curl
    jq
    wireguard-tools
    iproute2
    tcpdump
    # --- operating basics (lean on purpose; extend per engagement) ---
    tmux
    zellij
    neovim
    git
    ripgrep
    python3
    uv # Strix installs with `uv tool install strix-agent`
    openssh
    xauth # X11 forwarding cookie handling for `ssh -Y` (the browser)
  ];

  # `opcheck` — confirm the tunnel exit before you touch anything.
  # Capture curl's body AND exit status explicitly: piping straight into jq hid
  # the failure case, because jq on empty input (curl got nothing = tunnel down)
  # exits 0, so the `|| echo "no egress"` fallback never fired and opcheck
  # printed NOTHING — looking like a no-op instead of telling you wg0 is down.
  environment.shellAliases.opcheck = ''
    __r=$(curl -s --max-time 15 https://am.i.mullvad.net/json) && [ -n "$__r" ] \
      && printf '%s' "$__r" | jq -r \
        'if .mullvad_exit_ip then "EXIT OK -> \(.mullvad_exit_ip_hostname) (\(.country))" else "NOT ON MULLVAD — do not operate" end' \
      || echo "no egress (tunnel down = fail-closed, this is expected when wg0 is down)"
  '';
  environment.shellAliases.vpnrotate = "sudo vpn-rotate";
  environment.shellAliases.rotateon = "sudo systemctl start vpn-rotate.service vpn-rotate.timer && echo 'auto-rotate ON (now + every ${rotateInterval})'";
  environment.shellAliases.rotateoff = "sudo systemctl stop vpn-rotate.timer && echo 'auto-rotate OFF'";

  # ── Strix (AI pentest agent) ─────────────────────────────────────────────────
  # Not in nixpkgs. It is installed AUTOMATICALLY on first boot by the
  # strix-install service below (no manual `uv tool install`). Docker is its
  # sandbox runtime. Because the whole VM is the tunnel boundary we DON'T need the
  # host's strix-vpn network split — Strix uses the default Docker network and its
  # containers are fail-closed by the forward killswitch above. The OpenCode key
  # (OPENCODE_API_KEY) comes from the shared secrets mount, sourced above.
  virtualisation.docker.enable = true;

  # nix-ld: `uv tool install strix-agent` downloads a prebuilt, generic-linux
  # CPython and installs manylinux wheels (pydantic-core, etc.) — all dynamically
  # linked FHS binaries. NixOS can't exec those without nix-ld, so WITHOUT this
  # strix-install dies with "Could not start dynamically linked executable" and
  # strix never lands in ~/.local/bin. The laptop has nix-ld via common.nix (not
  # imported here). This is the CLI subset uv's CPython and Strix's wheels need —
  # no GUI stack (Caido and the browser run in-container / are nixpkgs-linked).
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      stdenv.cc.cc.lib
      glibc
      zlib
      openssl
      libffi
      ncurses
      readline
      bzip2
      xz
      sqlite
      util-linux
      glib
      libxml2
      libxslt
    ];
  };

  # Install strix-agent on first boot (and again automatically after `vm-reset`,
  # since /home is wiped with the overlay). It lands in ~/.local/bin and persists
  # across reboots within an engagement. Runs AFTER the tunnel so the PyPI pull
  # egresses via Mullvad; if the tunnel is down it fails and retries next boot.
  # On a fresh box give it a minute before the first `strix` (watch with
  # `systemctl status strix-install`).
  systemd.services.strix-install = {
    description = "Install strix-agent (uv tool) on first boot";
    after = [
      "redteam-vpn.service"
      "network-online.target"
    ];
    wants = [
      "redteam-vpn.service"
      "network-online.target"
    ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "operator";
      RemainAfterExit = true;
    };
    environment = {
      HOME = "/home/operator";
      SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      # Pin the interpreter uv fetches to 3.12 (what the laptop runs strix on);
      # uv otherwise grabs the newest (3.15), which Strix isn't proven against.
      UV_PYTHON = "3.12";
    };
    path = [ pkgs.uv ];
    script = ''
      if [ ! -x "$HOME/.local/bin/strix" ]; then
        uv tool install strix-agent
      fi
    '';
  };

  # Reuse the exact Caido-readiness patch from the home setup (single source).
  environment.etc."strix/pythonpath/sitecustomize.py".source = ../home/strix-caido-readiness.py;

  # Link ~/.strix/cli-config.json to the host-provided key: drop it at
  # ~/.config/redteam/secrets/strix-cli-config.json on the host.
  systemd.tmpfiles.rules = [
    "d /home/operator/.strix 0700 operator users -"
    "L+ /home/operator/.strix/cli-config.json - - - - /run/ops-secrets/strix-cli-config.json"
  ];

  # The `strix` wrapper — a bash port of modules/home/strix.nix minus the VPN
  # split: a throwaway per-run config copy (keeps the shared key pristine), a
  # fresh OpenCode session header per run, and the Caido patch on PYTHONPATH.
  environment.interactiveShellInit = ''
    export PATH="$HOME/.local/bin:$PATH" # uv tool install lands here
    # OpenCode key (and any other strix env) from the host secrets mount, so the
    # strix() child inherits OPENCODE_API_KEY exactly like the laptop does from
    # ~/.config/secrets/env. The file is `export OPENCODE_API_KEY=...`.
    [ -r /run/ops-secrets/env ] && . /run/ops-secrets/env
    strix() {
      local cfg
      cfg=$(mktemp --tmpdir strix-config.XXXXXX.json) || return 1
      cp ~/.strix/cli-config.json "$cfg" 2>/dev/null || echo '{"env":{}}' >"$cfg"
      PYTHONPATH="/etc/strix/pythonpath''${PYTHONPATH:+:$PYTHONPATH}" \
      LLM_EXTRA_HEADERS="{\"x-opencode-session\":\"$(</proc/sys/kernel/random/uuid)\",\"User-Agent\":\"strix-agent\"}" \
        command strix --config "$cfg" "$@"
      local rc=$?
      rm -f "$cfg"
      return $rc
    }
  '';

  # ── Headless access (SSH in from the host) ──────────────────────────────────
  # graphics=false below means QEMU opens NO GUI window and the serial console
  # no longer floods your shell; you reach the box over SSH instead. QEMU user-
  # net forwards host 127.0.0.1:2222 -> guest :22. The killswitch needs no change:
  # an inbound SSH connection's replies are `ct state established`, which the
  # output chain already accepts. Password auth is on (operator/operator); that's
  # fine for a localhost-only forwarded port on a disposable box — not exposed.
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = true;
      PermitRootLogin = "no";
      # Let `ssh -Y` carry a single GUI app's window (Firefox) to your host's
      # display. This forwards the DISPLAY only — the browser's *traffic* still
      # originates in the VM and exits the tunnel. See the Browser section below.
      X11Forwarding = true;
    };
  };
  networking.firewall.allowedTCPPorts = [ 22 ];
  virtualisation.forwardPorts = [
    {
      from = "host";
      host.port = 2222;
      guest.port = 22;
    }
  ];

  # ── Browser (manual web testing, cookie injection, "browse as the victim") ───
  # A hardened Firefox baked into the image. It RUNS in the VM — so its traffic
  # exits the Mullvad tunnel and its profile/cookies/fingerprint/any exploit stay
  # inside the disposable box — and merely DISPLAYS on your host over `ssh -Y`
  # (the `vm-gui` alias). The prefs below are applied to EVERY profile via
  # Firefox's autoconfig, so the browser is hardened the instant it launches;
  # there's nothing to toggle per session, and nothing happens "at ssh time".
  #
  # Profile lives at /home/operator/.mozilla (persists across reboots on the
  # overlay, dies on `vm-reset`) — never your real Firefox. To browse as a victim:
  # launch firefox, open devtools ▸ Storage ▸ Cookies, paste the session cookie,
  # reload. (resistFingerprinting is deliberately OFF — for adversary emulation a
  # vanilla browser blends in; an RFP'd one is itself a tell.)
  programs.firefox = {
    enable = true;
    preferences = {
      "media.peerconnection.enabled" = false; # no WebRTC local-IP leak
      "browser.safebrowsing.malware.enabled" = false; # never hand the target's
      "browser.safebrowsing.phishing.enabled" = false; # URLs to Google Safe
      "browser.safebrowsing.downloads.enabled" = false; # Browsing
      "geo.enabled" = false; # no geolocation
      "network.prefetch-next" = false; # no speculative fetches that
      "network.dns.disablePrefetch" = true; # dodge the proxy or tip off
      "network.predictor.enabled" = false; # the target before you click
      "network.captive-portal-service.enabled" = false; # no Mozilla beacons
      "network.connectivity-service.enabled" = false; # leaking outside the op
      "toolkit.telemetry.enabled" = false;
      "datareporting.healthreport.uploadEnabled" = false;
      "extensions.pocket.enabled" = false;
      "network.proxy.socks_remote_dns" = true; # if you SOCKS it, resolve remotely
      "browser.aboutConfig.showWarning" = false;
    };
    preferencesStatus = "locked";
  };

  # Forwarded X11 has no host GPU to talk to; force software GL so Firefox renders
  # over the SSH display instead of dying in a GLX-over-network error.
  environment.variables.LIBGL_ALWAYS_SOFTWARE = "1";

  # A browser with no fonts renders tofu boxes; ship a small, neutral set.
  fonts.enableDefaultPackages = true;
  fonts.packages = with pkgs; [
    dejavu_fonts
    liberation_ttf
  ];

  # ── VM sizing / console ─────────────────────────────────────────────────────
  virtualisation.memorySize = 4096;
  virtualisation.cores = 4;
  # Root overlay (ops.qcow2) cap. 8 GB was too small: Docker's Strix-sandbox +
  # Caido images, the uv-installed CPython 3.12 + strix-agent wheels, and the
  # per-scan ~/strix_runs all land here and filled it (ENOSPC mid-scan). The
  # qcow2 is sparse/thin-provisioned, so this larger virtual size only costs host
  # disk as it's actually used — raise further if big engagements need it.
  virtualisation.diskSize = 51200; # 50 GiB
  virtualisation.graphics = false; # headless: no GUI window, no console spam — SSH in (above)

  # Hush the store copy of the disk image path; keep the overlay in the cwd.
  virtualisation.useDefaultFilesystems = true;

  system.stateVersion = "25.11";
}
