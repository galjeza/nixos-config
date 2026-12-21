{ lib, pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ../../modules/system/common.nix
    ../../modules/system/ollama.nix
  ];

  networking.hostName = "desktop";

  # ── Local LLM server for the laptop ─────────────────────────────────────────
  # The RX 7600 XT has 16 GB of VRAM, twice the laptop's 4070, so it keeps far
  # more of the model on the GPU. Models and settings are shared
  # (modules/system/ollama.nix); this box also serves them to the laptop over
  # Tailscale, which reaches it as http://desktop:11434 (the "Ollama (desktop)"
  # provider in opencode). Ollama has no authentication, so it listens on every
  # interface but the firewall only admits the port on tailscale0: only the
  # tailnet's own devices can reach it, never the LAN.
  services.ollama.host = "0.0.0.0";
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 11434 ];

  # ── Graphics: AMD Radeon (Navi 33, RX 7600 XT) ──────────────────────────────
  # Mesa (RADV + radeonsi) comes from `hardware.graphics`, which `programs.sway`
  # and `programs.steam` in common.nix switch on, and needs no extra driver
  # packages — do NOT add amdvlk, it shadows RADV and is slower. This only
  # pulls amdgpu into the initrd so the card owns the console from the start
  # instead of handing over from simpledrm partway through boot (avoids the
  # mode flicker at handover).
  hardware.amdgpu.initrd.enable = true;

  # ── CS2 on the 34" ultrawide ────────────────────────────────────────────────
  # CS2 caps its horizontal FOV at 16:9, so native 3440x1440 only crops the
  # top and bottom. gamescope runs it at 2560x1440 with black side bars (pixel
  # for pixel a 27" 1440p screen) and, via --sdr-gamut-wideness (0 = accurate,
  # 1 = max), adds saturation: a stand-in for NVIDIA's digital vibrance, done
  # in the compositor, outside the game process, so nothing VAC can see.
  # --force-grab-cursor keeps the mouse in relative mode (no cursor escaping
  # mid-flick). Set CS2's own resolution to 2560x1440, 16:9, Fullscreen.
  # extraPackages puts gamescope inside Steam's FHS env, where launch options
  # run; a system-wide copy isn't on that PATH.
  programs.steam.extraPackages = [ pkgs.gamescope ];
  local.steamLaunchOptions."730" = lib.concatStringsSep " " [
    "gamescope -W 3440 -H 1440 -w 2560 -h 1440 -S fit -f"
    "--force-grab-cursor --sdr-gamut-wideness 0.5"
    "-- gamemoderun %command%"
  ];

  # ── Gaming ──────────────────────────────────────────────────────────────────
  # Steam + gamemode are in common.nix. Unlike the yoga there is no hybrid-GPU
  # offload and no second output here, so none of the laptop's PRIME /
  # XWayland-origin workarounds apply — the single Radeon drives everything and
  # the ultrawide already owns (0,0).
  #
  # While a game runs, gamemode pins the Radeon to its top DPM state
  # (power_dpm_force_performance_level = high, back to `auto` on exit). Left on
  # `auto`, a frame-capped game lets the card idle between frames and it
  # bounces between ~770 and ~2870 MHz — uneven frame times (micro-stutter).
  # gpu_device is the N in /sys/class/drm/cardN: the 7600 XT is card1 (card0
  # is unused since amdgpu is in the initrd). If that ever changes, gamemode
  # just logs an error and skips the GPU part.
  programs.gamemode.settings.gpu = {
    apply_gpu_optimisations = "accept-responsibility";
    gpu_device = 1;
    amd_performance_level = "high";
  };

  # ── Wi-Fi: Realtek RTL8852CE (rtw89) ────────────────────────────────────────
  # This is a *combo* Wi-Fi 6E + Bluetooth chip: both radios share the two
  # rear-panel RP-SMA antennas, and rtw89's BT-coexistence arbiter splits
  # airtime between them. Bluetooth was kept off (bluez disabled, btusb
  # blacklisted) while the original antenna was dead: Wi-Fi sat at -84 dBm and
  # BT had nothing left. Since 2026-12-15 two MikroTik HGO-antenna-OUT
  # dual-band sticks are fitted (-53 dBm, ~720 Mbit/s), so BT is back on for
  # headphones. Keep Wi-Fi on 5 GHz: BT is 2.4 GHz-only, so coexistence then
  # costs little. If Wi-Fi drops while BT audio plays, suspect the antennas
  # first.
  hardware.bluetooth = {
    enable = true;
    settings.General.Experimental = true; # battery % reporting for some devices
  };
  services.blueman.enable = true;

  boot.extraModprobeConfig = ''
    # rtw89 defaults to PCIe ASPM L1 + clock-request power saving, which on
    # AMD platforms causes throughput collapse and latency spikes. Irrelevant
    # power cost on a desktop.
    options rtw89_pci disable_aspm_l1=1 disable_aspm_l1ss=1 disable_clkreq=1
    # Wi-Fi power-save mode adds latency and stalls throughput on this driver.
    options rtw89_core disable_ps_mode=1
  '';

  # NetworkManager applies its own power saving on top of the driver's.
  networking.networkmanager.wifi.powersave = false;
}
