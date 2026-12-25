{
  config,
  lib,
  pkgs,
  theme,
  ...
}:

{
  # The palette is plain `_module.args`, so the system shares home-manager's:
  # the console colours (and with them the greeter) follow `active` too.
  imports = [
    ../home/theme.nix
    # Per-game Steam launch options a host forces (app id -> option), stamped
    # by the steam wrapper below. Unlike the default, these overwrite whatever
    # the Steam UI holds, so edit them here, not in Steam.
    {
      options.local.steamLaunchOptions = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
      };
    }
  ];

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];

      # Neovim nightly (the overlay in 'flake.nix') is built by nix-community's
      # CI against the overlay's own nixpkgs pin and pushed here. Without this
      # cache every `rebuild-update` compiles neovim from source. Both lists
      # merge with the NixOS defaults, so cache.nixos.org stays.
      substituters = [ "https://nix-community.cachix.org" ];
      trusted-public-keys = [
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];
    };

    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 7d";
    };

    optimise = {
      automatic = true;
      dates = [ "weekly" ];
    };
  };

  # Bootloader. Identical on both hosts (UEFI + systemd-boot); a host that
  # needs something else overrides it in its own file. configurationLimit caps
  # how many generations get a boot entry (and therefore a kernel + initrd on
  # the 1 GB ESP); older generations stay in the store and are still rolled
  # back to with `nixos-rebuild switch --rollback`, they just aren't listed in
  # the boot menu.
  boot.loader = {
    systemd-boot = {
      enable = true;
      configurationLimit = 5;
    };
    efi.canTouchEfiVariables = true;
  };

  # Enable networking
  networking.networkmanager.enable = true;

  # Mullvad VPN: the daemon + `mullvad` CLI, plus the desktop app. The module
  # also turns on systemd-resolved (mkDefault), which Mullvad uses to push its
  # DNS servers; NetworkManager hands its DNS to resolved on its own. LAN
  # traffic (KDE Connect, phones, printers) needs `mullvad lan set allow`.
  services.mullvad-vpn = {
    enable = true;
    gui.enable = true;
  };

  # Tailscale: a private network between the two hosts, at home or away. The
  # laptop uses the desktop's GPU through it (Ollama, as `desktop` via
  # MagicDNS; see hosts/desktop/configuration.nix). Log in once per machine
  # with `sudo tailscale up`. openFirewall opens its UDP port so the hosts
  # connect directly instead of through Tailscale's relays.
  services.tailscale = {
    enable = true;
    openFirewall = true;
  };

  # File-descriptor ceiling for the redteam-vm's virtiofs store share. The VM
  # mounts the host /nix/store via virtiofsd, which holds one open fd per store
  # inode the guest references. A heavy Strix scan (Docker-sandbox churn +
  # Python) drives that toward the default ~524k ceiling; once virtiofsd is out
  # of handles the guest can open NO store file — every binary dies with
  # "Error 23 / cannot open shared object file" and even ssh logins hang.
  # virtiofsd runs UNPRIVILEGED here (so --inode-file-handles can't help), so we
  # simply give it far more handles: raise the kernel per-process cap (fs.nr_open)
  # and the system-wide total (fs.file-max). The `vm` launcher (modules/home/
  # zsh.nix) prlimit()s itself up to this before boot, so virtiofsd inherits it.
  boot.kernel.sysctl = {
    "fs.nr_open" = 8388608;
    "fs.file-max" = 9437184;
  };

  # /etc/hosts as a real, writable file instead of a symlink into the read-only
  # store. Lime's `clime db-tunnel --hosts` points the RDS hostname at 127.0.0.1
  # with `sudo tee /etc/hosts` while the tunnel runs (so TLS hostname checks
  # pass), and drops the line again on exit. Every switch rewrites the file from
  # `networking.hosts`, which also clears a line a crashed tunnel left behind.
  environment.etc.hosts.mode = "0644";

  # Set your time zone.
  time.timeZone = "Europe/Ljubljana";

  # Wi-Fi regulatory domain. Without this the kernel sits on the "00" world
  # domain, which is the most conservative setting there is: reduced TX power,
  # no-initiate-radiation (passive/scan-only) on much of the 5GHz band, and no
  # 6GHz at all. Pinning it to SI unlocks the ETSI channel set and full legal
  # TX power. Needs the regulatory database to be present to take effect.
  hardware.wirelessRegulatoryDatabase = true;
  boot.kernelParams = [ "cfg80211.ieee80211_regdom=SI" ];

  # Keep KERN_ERR off the framebuffer console (NixOS default is 4, which lets it
  # through). Every resume on this hardware prints four harmless ACPI method
  # errors and an iwlwifi "Not valid error log pointer" line; whenever the panel
  # comes back under fbcon rather than the compositor, that is what fills the
  # screen, and it reads like the machine failed to boot. 3 leaves emerg/alert/
  # crit — a real panic still reaches the screen. Nothing is lost either way:
  # the suppressed messages still go to the journal.
  boot.consoleLogLevel = 3;

  # Select internationalisation properties.
  i18n.defaultLocale = "en_US.UTF-8";

  i18n.extraLocaleSettings = {
    LC_ADDRESS = "sl_SI.UTF-8";
    LC_IDENTIFICATION = "sl_SI.UTF-8";
    LC_MEASUREMENT = "sl_SI.UTF-8";
    LC_MONETARY = "sl_SI.UTF-8";
    LC_NAME = "sl_SI.UTF-8";
    LC_NUMERIC = "sl_SI.UTF-8";
    LC_PAPER = "sl_SI.UTF-8";
    LC_TELEPHONE = "sl_SI.UTF-8";
    LC_TIME = "sl_SI.UTF-8";
  };

  # Define a user account. Don't forget to set a password with 'passwd'.
  users.users.galjeza = {
    isNormalUser = true;
    description = "Gal Jeza";
    extraGroups = [
      "networkmanager"
      "wheel"
      "docker"
      # gamemode's polkit rule only lets this group switch the CPU governor
      # without an auth prompt; outside it `gamemoderun` silently does nothing.
      "gamemode"
    ];
    shell = pkgs.zsh;
  };
  programs.zsh = {
    enable = true;
    # home-manager's ~/.zshrc already runs compinit; without this /etc/zshrc
    # runs it a second time on every shell start.
    enableGlobalCompInit = false;
  };

  nixpkgs.config = {
    allowUnfree = true;
    # The Android SDK (modules/home/android.nix) is unfree *and* license-gated;
    # without this every androidenv derivation refuses to build.
    android_sdk.accept_license = true;
  };

  # GUI apps (browsers, meld, etc.) live in home.packages; keep this list to
  # CLI tools + things tied to system services (pritunl).
  environment.systemPackages = with pkgs; [
    vim
    wget
    curl
    pritunl-client
    anydesk
    zip
    unzip
    file-roller # archive backend for Thunar's "Extract here" (thunar-archive-plugin)
    iw # wifi link/signal/regdomain diagnostics
    pciutils # lspci
    usbutils # lsusb
    # adb/fastboot for Expo / React Native on a physical device. `programs.adb`
    # (and its "adbusers" group) is gone from nixpkgs: systemd >= 258 grants the
    # logged-in user access to plugged-in phones via uaccess automatically, so
    # the package on PATH is all that is left to do.
    android-tools
  ];

  systemd.services.pritunl-client = {
    description = "Pritunl Client Service";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = "${pkgs.pritunl-client}/bin/pritunl-client-service";
      Restart = "always";
      RestartSec = "5s";
    };
  };

  # Login via greetd + tuigreet instead of lightdm. lightdm runs its greeter on
  # a real X server (":0") and pam_systemd stamps that number onto the logind
  # session as its `Display` property. Sway's XWayland then starts while the
  # greeter is still alive, so it lands on ":1" — and anything that trusts
  # logind's `Display` over $DISPLAY talks to a display that no longer exists.
  # AnyDesk does exactly that: its local service spawns the control/tray process
  # with the logind number, that process dies on "Cannot open display", and the
  # whole app exits without ever showing a window. greetd starts no X server, so
  # XWayland gets ":0" and the two agree. Keep it that way.
  #
  # The session goes through systemd-cat so sway's log (and everything it
  # execs) lands in the journal — `journalctl -t sway`. Launched bare, greetd
  # hands sway /dev/tty1 as stdout/stderr, where nothing records it; lightdm
  # used to capture it, and without it a hung lock screen leaves no trace. A
  # wrapper script, not `--cmd "systemd-cat … sway"`, so tuigreet gets one word.
  #
  # The --theme names ANSI slots, not hex: tuigreet draws on the Linux console,
  # which can only show its 16-colour palette — set from theme.nix just below.
  # Blue borders and gold keys, as sway's focus colour and split indicator.
  #
  # Autologin (2026-12-09, the user's choice, along with dropping the lock
  # screen in sway.nix): initial_session starts sway as galjeza once per boot
  # with no prompt. Logging out falls back to default_session, the tuigreet
  # prompt.
  services.greetd =
    let
      swaySession = pkgs.writeShellScript "sway-session" "exec ${pkgs.systemd}/bin/systemd-cat --identifier=sway sway";
    in
    {
      enable = true;
      settings.initial_session = {
        command = "${swaySession}";
        user = "galjeza";
      };
      settings.default_session = {
        command = "${pkgs.tuigreet}/bin/tuigreet --time --remember --theme 'border=blue;prompt=blue;time=magenta;button=yellow' --cmd ${swaySession}";
        user = "greeter";
      };
    };

  # Every virtual console's palette, from theme.nix. Slot 0 is also the console
  # background, so it takes the theme bg rather than the terminal's `regular0`.
  # NixOS sets it as vt.default_* kernel params: a change shows after a reboot,
  # not after a switch.
  console.colors = with theme.colors.terminal; [
    background
    regular1
    regular2
    regular3
    regular4
    regular5
    regular6
    regular7
    bright0
    bright1
    bright2
    bright3
    bright4
    bright5
    bright6
    bright7
  ];

  # Sway. This is the only sway on the system: home-manager's
  # `wayland.windowManager.sway.package` points back at this package (see
  # 'modules/home/sway.nix'), so the wrapper and any `extraOptions` set on this
  # module are what actually run. The module also turns on everything a sway
  # session needs and that used to be spelled out here: polkit, the swaylock
  # PAM service, XWayland, the wlr + gtk portals and `hardware.graphics`
  # (Steam adds the 32-bit side).
  programs.sway = {
    enable = true;
    # Not cosmetic: swaybar renders SNI tray icons through gdk-pixbuf, which
    # only decodes SVG when librsvg's loader is registered. The gtk wrapper
    # sets GDK_PIXBUF_MODULE_FILE to a loader cache that includes it; without
    # it SVG-only tray icons (blueman) fall back to sway's red ":(".
    wrapperFeatures.gtk = true;
  };

  # Thunar, with the pieces Xfce normally supplies and a bare sway session
  # doesn't. As a plain package it has no "Extract here", no trash, no
  # automount and no thumbnails; each line below brings one of those back.
  # The home side (terminal action, default handlers) is 'modules/home/thunar.nix'.
  programs.thunar = {
    enable = true;
    plugins = with pkgs; [
      thunar-archive-plugin # right-click "Extract here" / "Create archive" (backend: file-roller)
      thunar-volman # automount + open removable drives
      thunar-media-tags-plugin # audio tags in Properties, tag-based bulk rename
    ];
  };
  programs.xfconf.enable = true; # where Thunar persists its own settings
  services.gvfs.enable = true; # trash, mounting, smb/sftp/mtp (phones) in the side pane
  services.tumbler.enable = true; # thumbnails: images, video, pdf, fonts

  # Secret service (org.freedesktop.secrets), which Claude Desktop needs to stay
  # signed in. Autologin means no password ever reaches PAM to unlock the
  # keyring, so it prompts once per boot unless it is created with an empty
  # password. Its SSH agent (on by default with it) is not wanted.
  services.gnome.gnome-keyring.enable = true;
  services.gnome.gcr-ssh-agent.enable = false;

  # nix-ld: allow dynamically linked FHS binaries (e.g. prebuilt Electron) to run.
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      stdenv.cc.cc.lib
      glibc
      zlib
      glib
      nss
      nspr
      atk
      at-spi2-atk
      at-spi2-core
      cups
      dbus
      expat
      libdrm
      libxkbcommon
      mesa
      libgbm
      alsa-lib
      cairo
      pango
      gdk-pixbuf
      gtk3
      fontconfig
      freetype
      libnotify
      libsecret
      systemd
      libx11
      libxcb
      libxcomposite
      libxcursor
      libxdamage
      libxext
      libxfixes
      libxi
      libxrandr
      libxrender
      libxscrnsaver
      libxtst
      libxkbfile
    ];
  };

  # Passwordless sudo for wheel (asked for 2026-12-09: the prompt was a
  # nuisance). The trade-off: anything running as the user gets root without a
  # prompt — including coding agents started with
  # --dangerously-skip-permissions, like zellij's "agents" tab. To keep a
  # prompt for everything except rebuilds, swap this for a
  # security.sudo.extraRules NOPASSWD entry on nixos-rebuild alone.
  security.sudo.wheelNeedsPassword = false;

  # Compressed swap in RAM. Neither host has a swap device, so when memory ran
  # out (an Ollama model plus a build plus a browser) the kernel had nowhere to
  # go and the machine tended to stall hard before the OOM killer fired. zram
  # gives it headroom without a disk; the defaults (zstd, up to 50% of RAM) are
  # fine.
  zramSwap.enable = true;

  # Audio via PipeWire
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;

    # Bluetooth headphones: stay in high-quality A2DP. By default WirePlumber
    # flips a headset to HSP/HFP (mono, 16 kHz "call" mode) the moment any app
    # opens a mic, and a game with voice chat does that constantly, so music
    # and game audio turn to mush. With autoswitch off the headphones keep
    # A2DP and the PC's own mic is used; pick the "Headset Head Unit" profile
    # in pavucontrol by hand for a call through the earbuds' mic. Codec order
    # is PipeWire's own priority (aptX > AAC > SBC-XQ > SBC), so the best one
    # the headphones support is chosen without config. Harmless on a host
    # without Bluetooth.
    wireplumber.extraConfig."52-bluetooth" = {
      "wireplumber.settings"."bluetooth.autoswitch-to-headset-profile" = false;
      "monitor.bluez.properties" = {
        "bluez5.enable-sbc-xq" = true;
        "bluez5.enable-hw-volume" = true;
      };
    };
  };

  # Firmware updates via LVFS. Run `fwupdmgr refresh` then `fwupdmgr update`
  # to pull and apply BIOS / Thunderbolt / SSD firmware updates.
  services.fwupd.enable = true;

  # Gaming. Both remaining hosts are personal machines that play games, so this
  # lives here rather than in a module only to be imported everywhere. Split it
  # back out if a headless/server host ever joins the flake.
  #
  # gamemode: CPU governor + priority tuning, applied to games through the
  # launch options stamped in below. Host-specific graphics workarounds do NOT
  # belong here — see the PRIME / XWayland notes in
  # 'hosts/lenovo-yoga/configuration.nix'.
  #
  # Steam has no global launch option, so every installed game gets one
  # stamped into its per-game setting each time Steam starts (see the script
  # for the rules: fills blanks only, never overrides a hand-set option).
  # Deliberately not done as `extraEnv` on Steam itself: that would put the
  # Steam client's own Chromium on the dGPU (see the glvnd EGL notes in the
  # lenovo-yoga host) and hold gamemode on for as long as Steam is open.
  programs.steam = {
    enable = true;
    package = pkgs.steam.override {
      extraPreBwrapCmds =
        let
          stamp = pkgs.writers.writePython3 "steam-launch-options" {
            libraries = [ pkgs.python3Packages.vdf ];
            flakeIgnore = [ "E501" ];
          } (builtins.readFile ./steam-launch-options.py);
          # nvidia-offload only exists on PRIME-offload hosts.
          prefix = lib.optionalString config.hardware.nvidia.prime.offload.enableOffloadCmd "nvidia-offload ";
        in
        "${stamp} ${lib.escapeShellArg "${prefix}gamemoderun %command%"} ${lib.escapeShellArg (builtins.toJSON config.local.steamLaunchOptions)} || true";
    };
  };
  programs.gamemode = {
    enable = true;
    settings = {
      # Upstream default is 0, i.e. no priority bump at all.
      general.renice = 10;
      custom = {
        start = "${pkgs.libnotify}/bin/notify-send 'GameMode on'";
        end = "${pkgs.libnotify}/bin/notify-send 'GameMode off'";
      };
    };
  };

  virtualisation.docker.enable = true;

  # Any graphical desktop gets speech-dispatcher by default, and with it
  # ~650 MB of mbrola TTS voices. Nothing here uses a screen reader or
  # browser text-to-speech.
  services.speechd.enable = false;

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It's perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "25.11"; # Did you read the comment?
}
