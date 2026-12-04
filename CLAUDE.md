# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Rebuild Commands

These aliases are defined in `modules/home/zsh.nix` and available in the shell:

```sh
rebuild            # nixos-rebuild switch --flake ~/nixos-config
rebuild-test       # nixos-rebuild test (doesn't make permanent)
rebuild-boot       # nixos-rebuild boot (applies on next boot)
rebuild-update     # nix flake update + rebuild switch
```

The aliases carry **no `#target`**: every host sets `networking.hostName` to its
own flake attr name, so `nixos-rebuild` resolves `nixosConfigurations.<hostname>`
by itself and the same alias is correct on every machine. To build for a host
you are *not* on, name it explicitly:
```sh
sudo nixos-rebuild switch --flake ~/nixos-config#desktop
```

To format Nix files (the flake's `formatter` output is `nixfmt-tree`, a treefmt
wrapper around `nixfmt` — what used to be called `nixfmt-rfc-style`):
```sh
nix fmt            # whole tree
nixfmt <file>      # one file
```

## Architecture

This is a NixOS flake-based configuration managing two hosts (`lenovo-yoga`, `desktop`) with a shared home-manager setup.

**`modules/system/common.nix`** — Config that is genuinely shared by **all** hosts (gaming included — split it out again if a headless host ever joins). Steam's wrapper runs `modules/system/steam-launch-options.py` before each start, which fills every installed game's blank launch option with `gamemoderun %command%` (prefixed `nvidia-offload` on PRIME hosts) — so don't set those per game by hand. **The display manager is deliberately greetd, not lightdm** — lightdm's X greeter owns `:0`, which pam_systemd stamps onto the logind session, while Sway's XWayland then lands on `:1`; anything reading logind's `Display` (AnyDesk does) talks to a dead display. See the comment in `common.nix` before switching back. The greetd session launches sway through `systemd-cat`, so sway's log is in the journal (`journalctl -t sway`) — bare, it went to `/dev/tty1` and was lost. `/etc/hosts` is deliberately a writable copy (`environment.etc.hosts.mode`), not a store symlink: Lime's `clime db-tunnel --hosts` edits it with `sudo tee` while the tunnel runs (`awscli2` + `ssm-session-manager-plugin` are in `default.nix`; `NPM_CONFIG_PREFIX` in `zsh.nix` lets `npm install -g` install `clime`). **There is one sway**: `programs.sway` here, and home-manager's `wayland.windowManager.sway.package` points back at it (`modules/home/sway.nix`) — left at its default, home-manager installs a second sway that wins on PATH and silently discards the gtk wrapper and any `extraOptions` set on the NixOS module. There is no `services.xserver` — XWayland, polkit, the swaylock PAM service, the portals and `hardware.graphics` all come from `programs.sway` (and `programs.steam`), so don't re-add them by hand. `nix.settings` adds the nix-community cache, which is where the neovim-nightly overlay's builds come from. Hardware- and machine-specific config lives in the host files, not here.

**`hosts/<name>/configuration.nix`** — Per-host config: hostname and anything hardware/machine-specific. (The bootloader is shared — both hosts are UEFI/systemd-boot — so it lives in `common.nix`; a host needing something else overrides it here.) `lenovo-yoga` (Intel + NVIDIA laptop) additionally carries the Yoga speaker fix (two parts, both needed: an `hda_model` SSID alias so the codec binds the TAS2781 woofer amps, and the `yoga-speaker-fix` service that reloads the amp driver once PipeWire is up, because the driver's first setup at boot leaves the woofers silent — see the comments there), bluetooth, KDE Connect (`programs.kdeconnect`, which opens its firewall ports; the daemon and tray indicator are home-manager services in `default.nix` keyed off that option), and battery conservation. **Its RTX 4070 is off in the default boot**: no driver, and a udev rule removes the card from the PCI bus, because the proprietary driver's NVPCF ACPI handler kept hard-freezing the machine while idle. NVIDIA/PRIME offload lives in the `nvidia` specialisation, a separate boot-menu entry for gaming. That entry also carries the `WLR_DRM_DEVICES=/dev/dri/card1` pin, `--unsupported-gpu`, and the suspend/resume override that skips `nvidia-sleep.sh`'s `chvt 63` (the suspect for resumes that came back to a dead lock screen), and an `ExecStartPre` that holds Ollama until the card's render node exists (Ollama probes GPUs once, at start, and otherwise lands on the CPU for the whole boot); see the comments there. Never pin a `cardN` outside that specialisation, because the DRM card numbering differs between the two boots. `desktop` (Ryzen 7 5800X + Radeon RX 7600 XT) carries amdgpu early-KMS and the RTL8852CE Wi-Fi tuning — including a deliberate **bluetooth-off** stance, since that card's Wi-Fi and BT radios share one antenna. `desktop` also opts **out of idle auto-suspend** (guarded in `modules/home/sway.nix` via `suspendOnIdle`) — S3 resume hangs that machine hard; see the comment there before re-enabling it. Each imports `hardware-configuration.nix`, `../../modules/system/common.nix` (which also holds the 5-generation boot-menu cap) and `../../modules/system/ollama.nix`; `lenovo-yoga` imports `strix-vpn.nix` as well.

**`modules/system/ollama.nix`** — Ollama (Vulkan build) for opencode, shared by both hosts: the models (`loadModels`) and the context/KV-cache settings, which must match `limit.context` in `~/.config/opencode/opencode.jsonc`. `desktop` additionally serves it to the laptop over **Tailscale** (`services.tailscale` in `common.nix`): `services.ollama.host = "0.0.0.0"`, but the port is opened only on `tailscale0` — Ollama has no auth, so never open it on the LAN. opencode on the laptop has one provider per machine (`ollama` local, `ollama-desktop` at `http://desktop:11434/v1`).

**`modules/system/strix-vpn.nix`** — `lenovo-yoga` only. Routes *only* the Strix pentest sandbox's Docker network (`strix-vpn`) through a Mullvad WireGuard interface (`wg-strix`, no routes of its own), with a killswitch and DNS forced through the tunnel; the host and its LLM calls stay on the normal connection. `strix-vpn-rotate` picks a fresh exit and is run by the `strixvpn` zsh wrapper in `modules/home/strix.nix`.

**`modules/home/`** — Home-manager modules, all imported by `default.nix`:
- `theme.nix` — **The colour palette, for the whole desktop.** Defines `vague`, `moonfly`, `duskfox` and `oxocarbon` (semantic names + a 16-colour terminal palette each), picks one via `active`, and hands it to every other module as the `theme` argument. Re-theming sway, swaylock, wmenu, mako, foot, the bar and the zsh prompt is the one-line `active` change. The UI font is the `font` line in the same file; its Nerd Font package has to be in `home.packages` (`default.nix`). `common.nix` imports it too, for `console.colors` — the VT palette the tuigreet greeter draws with (kernel params, so that part shows after a reboot)
- `gh.nix` — GitHub CLI. Owns `~/.config/gh/config.yml` and, via `programs.gh.extensions`, the `~/.local/share/gh/extensions` tree — so extensions come from nixpkgs, never `gh extension install`. `gh skill install` stays imperative (skills aren't packaged)
- `android.nix` — Android SDK/NDK for React Native + Expo. Versions are pinned to what the Expo project resolves to — read the comment before touching them
- `strix.nix` — Everything for Strix (AI pentest agent, installed with `uv tool install strix-agent`, not from nixpkgs): `uv`, the `strix` and `strixvpn` zsh wrappers, and the Strix sitecustomize (`strix-caido-readiness.py`, loaded as `sitecustomize` through `PYTHONPATH`) which carries two runtime patches: the Caido readiness window, and a sandbox-DNS pin that injects `--dns` into the VPN sandbox so lookups don't leak past the Mullvad split (gated on `STRIX_DOCKER_SANDBOX_DNS`, which `strixvpn` sets; `strixvpn` also fails closed if the sandbox's DNS egress isn't through the tunnel). Read the comments before touching the wrappers
- `tetrio.nix` — TETR.IO desktop client (unfree). Three toggles at the top of the file: `withTetrioPlus` (third-party cosmetic mod — replaces `app.asar`, builds from source, on), `nativeWayland` (sets `NIXOS_OZONE_WL` for this package only, so the Electron client skips Xwayland and with it the fullscreen-origin bug `Mod+g` game mode works around), and `mesaEgl` — **which is load-bearing on `lenovo-yoga`**: glvnd otherwise hands Electron NVIDIA's `libEGL` while sway composites on the Intel iGPU, so no i915 dmabuf can be imported and the client dies in a GL-context-loss loop without ever drawing a frame. Read the comment before touching it. The `tetrio://` scheme handler lives in `xdg.nix` with the other handlers
- `zellij.nix` — Zellij terminal multiplexer. Takes its theme *name* from `theme.nix` and installs the matching `zellij-themes/<name>.kdl`. `vague` and `moonfly` are upstream KDL verbatim (per-widget emphasis colours that don't derive from a 7-colour palette); `duskfox` and `oxocarbon`, which zellij doesn't ship, are derived (duskfox from nightfox's legacy palette, oxocarbon from the duskfox file with oxocarbon's colours), as their header comments say — so a new global theme needs a matching `.kdl` file there, or the build fails

## Key Conventions

- **Theme**: palettes live in `modules/home/theme.nix` and nowhere else — never hardcode hex in a home module, take the `theme` argument. `active` is `oxocarbon` (gold slot is pink — oxocarbon has no yellow). Its ANSI slots are semantic, not upstream's (which puts blue in red) — see the comment in `theme.nix`. Three alternatives stay defined: `duskfox`, `moonfly` and `vague`. `nvim` is themed in `nvim/` (`colorscheme oxocarbon` in `40_plugins.lua`), not here — switch it alongside `active`.
- **`stateVersion`**: `"25.11"` — do not change without reading the NixOS docs on state version migration.
- **`networking.hostName` must equal the flake attr name** for that host. The `rebuild` aliases depend on it (see above); breaking the match makes `rebuild` either fail or apply the wrong machine's config.
- **Shared home-manager modules must degrade on hosts that lack the hardware.** `modules/home/` is imported by both hosts, so anything hardware-dependent has to be guarded — the sway status bar tolerates a missing `BAT0`, and the `blueman-applet` service is only enabled when `osConfig.hardware.bluetooth.enable` is set.
- **Neovim config** lives in `nvim/` (repo root) and is symlinked to `~/.config/nvim` via `xdg.configFile` in `neovim.nix`. Edit files here; changes take effect after `rebuild` or after re-sourcing home-manager.
