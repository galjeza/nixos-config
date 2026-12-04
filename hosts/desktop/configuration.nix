{ ... }:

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

  # ── Gaming ──────────────────────────────────────────────────────────────────
  # Steam + gamemode are in common.nix. Unlike the yoga there is no hybrid-GPU
  # offload and no second output here, so none of the laptop's PRIME /
  # XWayland-origin workarounds apply — the single Radeon drives everything and
  # the ultrawide already owns (0,0).

  # ── Wi-Fi: Realtek RTL8852CE (rtw89) ────────────────────────────────────────
  # This is a *combo* Wi-Fi 6E + Bluetooth chip: both radios share the same
  # antenna path, and rtw89's BT-coexistence arbiter hands airtime to BT
  # whenever the BT side is live. This box has no use for Bluetooth, so the BT
  # function is kept unbound entirely — bluez off AND btusb blacklisted, so
  # the radio never initialises and coexistence never kicks in. (Leaving
  # `hardware.bluetooth.enable = false` alone is not enough: btusb still binds
  # the USB BT function and powers the radio.)
  hardware.bluetooth.enable = false;
  boot.blacklistedKernelModules = [ "btusb" ];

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
