{
  config,
  lib,
  pkgs,
  ...
}:

{
  imports = [
    ./hardware-configuration.nix
    ../../modules/system/common.nix
    ../../modules/system/ollama.nix
  ];

  networking.hostName = "lenovo-yoga";

  # Cap battery charge at ~60% via ideapad EC conservation mode.
  systemd.tmpfiles.rules = [
    "w /sys/devices/pci0000:00/0000:00:1f.0/PNP0C09:00/VPC2004:00/conservation_mode - - - - 1"
  ];

  # Low-battery action. Sway (unlike GNOME/Plasma, whose modules turn it on)
  # gets no UPower, so nothing acted at low charge: on 2026-10-16 a lid-closed
  # suspend on battery woke at the 10% ACPI alarm, then looped suspend/wake
  # until the battery died. PowerOff because there is no swap, which the
  # default HybridSleep and Hibernate both need; Suspend is what looped.
  services.upower = {
    enable = true;
    criticalPowerAction = "PowerOff";
  };
  # The unit is only D-Bus-activated (no WantedBy), so the critical action
  # would depend on some client happening to query UPower. Start it at boot.
  systemd.services.upower.wantedBy = [ "multi-user.target" ];

  # Power profiles (balanced / power-saver / performance), switched with
  # `powerprofilesctl set <profile>`. The same daemon GNOME and Plasma use;
  # without it the laptop had no power management at all. It leaves the
  # charge cap above alone. Don't add TLP alongside it: the two conflict.
  services.power-profiles-daemon.enable = true;

  # ── Graphics: Intel iGPU; the RTX 4070 only in the "nvidia" boot entry ─────
  # The proprietary driver hard-froze this machine ten times between
  # 2026-08-26 and 2026-10-21, mostly while idle on the lock screen. The
  # firmware sends the card ACPI `Notify(NPCF, 0xC0)` power-budget events, and
  # the driver's handler (`rm_acpi_nvpcf_notify`) page-faults on the
  # kacpi_notify workqueue with IRQs off. The panel keeps its last frame lit,
  # keys and a power-button tap do nothing because the kernel is gone, and on
  # 10-21 not even a 10 s hold cut the power: it sat there until the battery
  # was flat. Newer drivers and kernels didn't fix it, and no module parameter
  # turns the handler off (NVIDIA forum t/385856, open-gpu-kernel-modules#860).
  #
  # So the default boot never loads the driver and takes the card off the PCI
  # bus. The desktop loses nothing: eDP-1 and HDMI-A-1 both hang off the Intel
  # card, and the NVIDIA card's only connector (eDP-2) is never connected.
  # The "nvidia" entry brings PRIME offload back, and the freeze risk with it.
  # Since 2026-12-06 it is the *default* boot entry (see extraInstallCommands
  # below the specialisation); pick the plain entry in the boot menu if the
  # freezes return.
  #
  # `hardware.graphics` itself is switched on by `programs.sway` and
  # `programs.steam` in common.nix; only the Intel driver bits are
  # host-specific.
  hardware.graphics.extraPackages = with pkgs; [
    intel-media-driver # VAAPI for Meteor Lake
    vpl-gpu-rt # Intel Quick Sync runtime
  ];

  # Inert in the default boot: the whole nvidia module sits behind
  # `hardware.nvidia.enabled`, which only the "nvidia" entry turns on. It lives
  # out here so `enableOffloadCmd` reads true in both boots, and common.nix
  # stamps `nvidia-offload` into Steam launch options whichever one Steam
  # first sees a game in.
  hardware.nvidia.prime = {
    offload = {
      enable = true;
      enableOffloadCmd = true;
    };
    # Bus IDs verified from /sys: Intel 00:02.0, NVIDIA 01:00.0
    intelBusId = "PCI:0:2:0";
    nvidiaBusId = "PCI:1:0:0";
  };

  # Default boot: remove the card from the PCI bus as soon as udev sees it, so
  # nothing can bind to it and its root port is free to drop it into D3cold. A
  # driverless card left on the bus sits in D0 and keeps the port awake. The
  # blacklist covers a later PCI rescan bringing it back.
  boot.blacklistedKernelModules = lib.mkIf (!config.hardware.nvidia.enabled) [
    "nouveau"
    "nova_core"
    "nvidiafb"
  ];
  services.udev.extraRules = lib.mkIf (!config.hardware.nvidia.enabled) ''
    ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{power/control}="auto", ATTR{remove}="1"
  '';
  # ── Local LLM: Ollama (modules/system/ollama.nix) ─────────────────────────
  # Here it uses the RTX 4070 (8 GB) in the "nvidia" entry, with ~75% of the
  # model in system RAM; in the default boot (card off the bus) it runs on the
  # CPU. The desktop's 16 GB Radeon serves the same models over Tailscale
  # (the "Ollama (desktop)" provider in opencode). The nvidia entry loads the
  # driver early so Ollama can see the card; see the specialisation below.

  # Steam launch options already say `nvidia-offload gamemoderun %command%`.
  # Without the driver, the command still has to exist; the game simply runs
  # on the Intel GPU.
  environment.systemPackages = lib.mkIf (!config.hardware.nvidia.enabled) [
    (pkgs.writeShellScriptBin "nvidia-offload" ''exec "$@"'')
  ];

  specialisation.nvidia.configuration = {
    system.nixos.tags = [ "nvidia" ];

    services.xserver.videoDrivers = [ "nvidia" ];

    # Pin Sway/wlroots to the Intel iGPU so it doesn't try to use the NVIDIA
    # card for display. With the driver loaded, card1 = i915 (the NVIDIA card
    # at PCI 01:00.0 enumerates as card0). In the default boot there is only
    # one card, so nothing is pinned there. Cannot use the by-path identifier
    # because WLR_DRM_DEVICES splits on ':' and PCI paths contain colons.
    environment.sessionVariables.WLR_DRM_DEVICES = "/dev/dri/card1";

    # The pin above only picks sway's display GPU. glvnd still hands every EGL
    # client NVIDIA's libEGL first (10_nvidia.json sorts before 50_mesa.json),
    # and that opens /dev/nvidia0 and allocates video memory, so the card never
    # reaches RTD3: with sway running it sat in D0 ~90% of the time
    # (2026-12-06). Nothing in the session draws on the NVIDIA card, so give
    # the whole session Mesa's EGL only. The same mismatch is what stopped
    # Electron apps from ever drawing a frame (see tetrio.nix). Vulkan (Proton,
    # `nvidia-offload` games) and GLX don't read this variable.
    environment.sessionVariables.__EGL_VENDOR_LIBRARY_FILENAMES = "/run/opengl-driver/share/glvnd/egl_vendor.d/50_mesa.json";

    # With the proprietary NVIDIA driver loaded, sway puts a red "Proprietary
    # GPU drivers are not supported" swaynag bar on screen at every start
    # (older releases refused to start at all); this flag silences it. The
    # iGPU still drives the display via PRIME. It takes effect because
    # home-manager runs this module's sway package — see 'modules/home/sway.nix'.
    programs.sway.extraOptions = [ "--unsupported-gpu" ];

    hardware.nvidia = {
      modesetting.enable = true;
      powerManagement = {
        enable = true;
        finegrained = true;
      };
      open = false;
      nvidiaSettings = true;
      # Pinned to 620.73.04, the last driver that held up here. The NVPCF
      # freeze (see the top of the graphics section) came back with 620.85.02,
      # brought in by a flake.lock bump: ~20 boots on 620.73.04 from
      # 2026-12-06 to 12-14 with no oops, then two freezes (12-14 20:26 and
      # 12-15 11:14) in the first 17 h on 620.85.02. Hashes are nixpkgs'
      # own for 620.73.04 (rev f13cc226). Test a newer driver before
      # unpinning, and drop the pin if it stops building against a new kernel.
      package = config.boot.kernelPackages.nvidiaPackages.mkDriver {
        version = "620.73.04";
        sha256_64bit = "sha256-tfLi1dqENbMlOTBAFbib9+si/grsjNaQW3puip+bjxs=";
        sha256_aarch64 = "sha256-45QZFS3Hs9hN4tKRrfmripADVpZQqksB7pAEZaS+XkA=";
        openSha256 = "sha256-+GPU2bXC/QWZTt0eH3dTvI0bMAta1GCdU2WFI4E4LWE=";
        settingsSha256 = "sha256-Wrv0F7Eo9X/0Xv5DclI9aIe3FcRtbu9okQJuWBjL8es=";
        persistencedSha256 = "sha256-QOndl1q7veD5aB6AfEe0/K2QHR8+ftLsei/aQrUCN3Q=";
      };
    };

    # When the NVPCF oops hits, the kernel is wedged: keys and the power
    # button do nothing, and a 10 s hold doesn't always cut power, so the only
    # way out has been to let the battery drain (10-21, 12-14, 12-15). Make
    # any kernel oops panic and reboot 10 s later instead. The cost is that an
    # oops this boot could otherwise limp past now reboots too. The oops is
    # still in the previous boot's journal (`journalctl -b -1 -k`).
    boot.kernelParams = [
      "oops=panic"
      "panic=10"
    ];

    # powerManagement.enable wraps every suspend in nvidia-sleep.sh, which does
    # `chvt 63` before sleeping and switches back on resume so an X server on
    # the NVIDIA card lets go of it. Nothing here displays on that card (sway
    # is pinned to the iGPU above), so all the round-trip does is make sway
    # drop and re-take its VT, DRM master and every input device while
    # swaylock holds the lock. It is the prime suspect for the "dead lock
    # screen" resumes — dark screen, keys do nothing, power button the only way
    # out — which began with the move to greetd (sway on VT1, 2026-09-15): none
    # in the month before, near-daily after. Keep the driver notification (it
    # is what saves VRAM under PreserveVideoMemoryAllocations), drop the VT
    # switch.
    systemd.services =
      let
        nvidiaSleep =
          state:
          lib.mkForce (
            pkgs.writeShellScript "nvidia-${state}" ''
              [ -e /proc/driver/nvidia/suspend ] || exit 0
              echo ${state} > /proc/driver/nvidia/suspend
            ''
          );
      in
      {
        nvidia-suspend.serviceConfig.ExecStart = nvidiaSleep "suspend";
        nvidia-resume.serviceConfig.ExecStart = nvidiaSleep "resume";

        # Ollama discovers its GPUs once, at process start, and caches that for
        # the process's whole life. With finegrained RTD3 the 4070 sits in
        # D3cold when idle, and if Ollama (re)starts in that window its Vulkan
        # enumeration misses the card and it then runs 100% on CPU until the
        # next restart — silent, visible only as slowness (`ollama ps` shows
        # CPU). Boots are fine (card freshly awake); a `rebuild` or crash that
        # restarts the unit while the card sleeps is what bites (seen
        # 2026-12-06). Wake the card to D0 just before `serve` starts, so
        # discovery always sees it; it drops back to RTD3 once Ollama unloads
        # the model, so idle battery is unaffected. This is NOT the cgroup
        # DeviceAllow race the boot.kernelModules comment below rules out — here
        # the devices are allowed, the card is merely asleep. Leading `-`: a
        # failed wake never blocks `serve` (degrades to the CPU fallback, never
        # worse). nvidia-smi is version-matched to the loaded driver through the
        # package reference, so no NVML mismatch.
        ollama.serviceConfig.ExecStartPre = lib.mkBefore [
          "-${config.hardware.nvidia.package.bin}/bin/nvidia-smi --query-gpu=name --format=csv,noheader"
        ];
      };

    # Load the driver from systemd-modules-load (part of sysinit), so it is in
    # before any service starts. Left to udev coldplug it arrived at ~10.3 s,
    # after Ollama had started at ~9.9 s, and Ollama never saw the card
    # (2026-12-04/06): systemd turns the ollama unit's `DeviceAllow =
    # char-nvidia-*` names into device numbers from /proc/devices when the
    # unit starts, and before nvidia.ko registers them there is nothing to
    # allow. The cgroup then denies /dev/nvidia0 for the life of the service.
    # Waiting inside the unit (an earlier ExecStartPre fix) can't help, because
    # the device list is already fixed by then.
    boot.kernelModules = [
      "nvidia"
      "nvidia_uvm"
    ];
  };

  # Boot the "nvidia" entry by default; the plain (card-off) entry stays in the
  # menu as the fallback if the NVPCF freezes above come back. systemd-boot has
  # no "default specialisation" option, and entry files are named after a hash
  # of their contents, so no `default` glob can pick one out. Instead, after
  # the installer writes loader.conf, look up which generation it made the
  # default, find that generation's "(nvidia)" entry and point `default` at it.
  # If anything is not found, loader.conf is left as the installer wrote it.
  boot.loader.systemd-boot.extraInstallCommands =
    let
      esp = config.boot.loader.efi.efiSysMountPoint;
    in
    ''
      PATH=${
        lib.makeBinPath (
          with pkgs;
          [
            coreutils
            gnugrep
            gnused
          ]
        )
      }:$PATH
      conf=${esp}/loader/loader.conf
      cur=$(sed -n 's/^default //p' "$conf")
      # Strip any boot-counting suffix to get the plain entry id.
      cur_file=""
      case "$cur" in
        "" | *"*"*) ;; # installer fell back to a glob: leave it alone
        *) cur_file=$(ls ${esp}/loader/entries/"''${cur%.conf}"*.conf 2>/dev/null | head -n1 || true) ;;
      esac
      if [ -n "$cur_file" ]; then
        ver=$(sed -n 's/^version //p' "$cur_file")
        for e in ${esp}/loader/entries/nixos-*.conf; do
          if grep -qx "version $ver" "$e" && grep -q '^title .*(nvidia)' "$e"; then
            id=$(basename "$e" | sed -E 's/\+[0-9]+(-[0-9]+)?\.conf$/.conf/')
            sed -i "s|^default .*|default $id|" "$conf"
            echo "systemd-boot: default entry is the nvidia specialisation ($id)"
            break
          fi
        done
      fi
    '';

  # ── Gaming ──────────────────────────────────────────────────────────────────
  # Steam + gamemode are in common.nix.
  #
  # NOTE: gamescope was tried to fix the XWayland mouse-offset ("can't click
  # buttons") issue, but nested gamescope is broken on this Intel+NVIDIA
  # hybrid (cross-GPU swapchain sharing fails, games die on the first frame).
  # Use the game's own Borderless Windowed mode instead — no resolution change
  # means no XWayland pointer offset, and clicks land correctly.

  # ── Audio: Yoga Pro 9 16IMH9 speaker workaround ─────────────────────────────
  # The speakers hang off TAS2781 i2c smart amps, which only get their firmware
  # and DSP profile when the ALC287 codec is given ALC287_FIXUP_TAS2781_I2C.
  # The kernel has that quirk under this machine's *codec* SSID (17aa:38d6),
  # but PCI SSIDs are matched first, and the PCI SSID here (17aa:3811) collides
  # with the "Legion S7 15IMH05" entry — so the wrong fixup wins, the amps are
  # never bound, and the speakers come out quiet with no bass.
  #
  # "17aa:38d6" is an SSID alias: it tells the fixup lookup to behave as if that
  # were the ID, since the TAS2781 fixup has no model name of its own. The
  # option goes to the SOF driver because SOF owns this card (it has DMICs);
  # 'snd-hda-intel model=' is never read here.
  #
  # Working: 'journalctl -k -b | grep -E "picked fixup|TIAS2781"' shows the
  # codec line "for alias SSID 17aa:38d6" and then "bound i2c-TIAS2781:00".
  boot.extraModprobeConfig = ''
    options snd-sof-intel-hda-generic hda_model=17aa:38d6
  '';

  # Binding is necessary but not sufficient. The amp driver's first setup at
  # boot leaves the two woofer amps dead — it reports no error, the mixer
  # controls appear, and only the tweeters play. Reloading the driver once the
  # user's PipeWire has the speaker sink open sets them up properly (reloading
  # earlier does not), so that is what this service does, at boot and again
  # after every resume. Known bug on this model, no upstream fix yet; approach
  # from https://github.com/Reidafesta/yoga-pro-9-speaker-fix.
  #
  # Two things keep it working afterwards:
  #  - 'Speaker Force Firmware Load': without it, each time the sink reopens
  #    after going idle the driver only switches the amps on, without their DSP
  #    program, and the woofers are gone again. With it, every reopen is a full
  #    setup — which takes ~2.5 s, during which there is no bass.
  #  - hence the WirePlumber rule below: keep the sink open for 5 min of
  #    silence instead of 5 s, so that delay is rare.
  #
  # Check: 'journalctl -t yoga-speaker-fix -b' should end in "done".
  systemd.services.yoga-speaker-fix =
    let
      sleepTargets = [
        "suspend.target"
        "hibernate.target"
        "suspend-then-hibernate.target"
      ];
    in
    {
      description = "Reload the TAS2781 woofer amp driver once user audio is up";
      wantedBy = [ "multi-user.target" ] ++ sleepTargets;
      after = sleepTargets;
      serviceConfig = {
        # "exec", not "oneshot": the script waits for a login, boot must not.
        Type = "exec";
        SyslogIdentifier = "yoga-speaker-fix";
        ExecStart = lib.getExe (
          pkgs.writeShellApplication {
            name = "yoga-speaker-fix";
            runtimeInputs = with pkgs; [
              alsa-utils
              coreutils
              gawk
              gnugrep
              kmod
              pulseaudio # pactl
              systemd
              util-linux # runuser
            ];
            text = ''
              mod=snd_hda_scodec_tas2781_i2c
              amp=/sys/bus/i2c/devices/i2c-TIAS2781:00

              # pactl as the given uid: root can't reach a user's PipeWire.
              upactl() {
                local uid=$1
                shift
                runuser -u "$(id -nu "$uid")" -- \
                  env XDG_RUNTIME_DIR="/run/user/$uid" pactl "$@"
              }

              # "uid sink" for every logged-in user whose PipeWire has the speakers.
              speaker_sinks() {
                local sock uid sink
                for sock in /run/user/*/pulse/native; do
                  [ -S "$sock" ] || continue
                  uid=$(stat -c %u "$sock")
                  [ "$uid" -ge 1000 ] || continue
                  sink=$(upactl "$uid" list short sinks 2>/dev/null |
                    awk '/Speaker__sink/ { print $2; exit }') || true
                  [ -n "$sink" ] && echo "$uid $sink"
                done
                return 0
              }

              # 1. The codec has to have picked the amps up at all (hda_model above).
              for _ in $(seq 120); do
                journalctl -k -b -o cat | grep -q 'bound i2c-TIAS2781' && break
                sleep 0.5
              done
              journalctl -k -b -o cat | grep -q 'bound i2c-TIAS2781' || {
                echo "amps never bound to the codec, giving up"
                exit 1
              }

              # 2. Wait, however long, for a login whose PipeWire shows the speakers.
              until [ -n "$(speaker_sinks)" ]; do sleep 1; done

              # 3. Reload. Right after boot the module can still be busy loading
              #    firmware, so retry for a while.
              for _ in $(seq 60); do
                modprobe -r "$mod" 2>/dev/null && break
                sleep 0.5
              done
              modprobe "$mod"
              sleep 2

              # Keep the amps out of runtime suspend.
              [ -w "$amp/power/control" ] && echo on > "$amp/power/control"

              # 4. Full amp setup on every sink reopen. A reload resets this switch.
              for card in /proc/asound/card[0-9]*; do
                amixer -q -c "''${card##*card}" \
                  cset iface=CARD,name='Speaker Force Firmware Load' on 2>/dev/null || true
              done

              # 5. Close and reopen the sink so the setup happens now.
              speaker_sinks | while read -r uid sink; do
                upactl "$uid" suspend-sink "$sink" 1 || true
                sleep 1
                upactl "$uid" suspend-sink "$sink" 0 || true
              done
              echo "done"
            '';
          }
        );
      };
    };

  services.pipewire.wireplumber.extraConfig."51-yoga-speaker-suspend" = {
    "monitor.alsa.rules" = [
      {
        matches = [ { "node.name" = "~alsa_output.*Speaker__sink"; } ];
        actions.update-props."session.suspend-timeout-seconds" = 300;
      }
    ];
  };

  # ── Bluetooth ───────────────────────────────────────────────────────────────
  # Bluetooth + Blueman GUI (blueman-manager for pairing; the blueman-applet
  # tray is a home-manager service keyed off this option, see
  # 'modules/home/default.nix').
  #
  # The lid switch needs no config: logind's defaults already are "suspend on
  # close, ignore while docked" (an external monitor counts as docked). There
  # is no lock screen (see 'modules/home/sway.nix'): swayidle's before-sleep
  # hook only powers the outputs back on, so the lid opens to the desktop.
  hardware.bluetooth = {
    enable = true;
    settings.General.Experimental = true; # battery % reporting for some devices
  };
  services.blueman.enable = true;

  # ── KDE Connect: phone ↔ laptop (notifications, files, clipboard) ───────────
  # Installs kdeconnect-kde and opens its ports (TCP+UDP 1714–1764). The daemon
  # and tray indicator are home-manager user services keyed off this option
  # (see 'modules/home/default.nix'), because sway ignores XDG autostart.
  programs.kdeconnect.enable = true;
}
