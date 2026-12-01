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

To check a flake for errors without building:
```sh
nix flake check
```

## Architecture

This is a NixOS flake-based configuration managing two hosts (`lenovo-yoga`, `desktop`) with a shared home-manager setup.

**`flake.nix`** — Entry point. Every host is built by the same `mkHost` helper over the `hosts` list, so adding a machine is one string plus a `hosts/<name>/` directory. Wires in `home-manager` and the `neovim-nightly-overlay`; all hosts share one `homeManagerModule` pointing to `modules/home/default.nix` for user `galjeza`. Also exposes `formatter` so `nix fmt` works.

**`modules/system/common.nix`** — Config that is genuinely shared by **all** hosts: nix settings + GC/store optimise, the bootloader (UEFI systemd-boot, 5 boot entries), locale, timezone (`Europe/Ljubljana`), user account, networking, Docker, Sway + X11, greetd/tuigreet login, PipeWire, nix-ld, polkit, XDG portals, and gaming (Steam + gamemode — both hosts are personal machines; split it out again if a headless host ever joins). Steam's wrapper runs `modules/system/steam-launch-options.py` before each start, which fills every installed game's blank launch option with `gamemoderun %command%` (prefixed `nvidia-offload` on PRIME hosts) — so don't set those per game by hand. **The display manager is deliberately greetd, not lightdm** — lightdm's X greeter owns `:0`, which pam_systemd stamps onto the logind session, while Sway's XWayland then lands on `:1`; anything reading logind's `Display` (AnyDesk does) talks to a dead display. See the comment in `common.nix` before switching back. The greetd session launches sway through `systemd-cat`, so sway's log is in the journal (`journalctl -t sway`) — bare, it went to `/dev/tty1` and was lost. `/etc/hosts` is deliberately a writable copy (`environment.etc.hosts.mode`), not a store symlink: Lime's `clime db-tunnel --hosts` edits it with `sudo tee` while the tunnel runs (`awscli2` + `ssm-session-manager-plugin` are in `default.nix`; `NPM_CONFIG_PREFIX` in `zsh.nix` lets `npm install -g` install `clime`). Hardware- and machine-specific config lives in the host files, not here.

**`hosts/<name>/configuration.nix`** — Per-host config: hostname and anything hardware/machine-specific. (The bootloader is shared — both hosts are UEFI/systemd-boot — so it lives in `common.nix`; a host needing something else overrides it here.) `lenovo-yoga` (Intel + NVIDIA laptop) additionally carries Waydroid, the Yoga speaker fix (two parts, both needed: an `hda_model` SSID alias so the codec binds the TAS2781 woofer amps, and the `yoga-speaker-fix` service that reloads the amp driver once PipeWire is up, because the driver's first setup at boot leaves the woofers silent — see the comments there), lid-switch behaviour, bluetooth, KDE Connect (`programs.kdeconnect`, which opens its firewall ports; the daemon and tray indicator are home-manager services in `default.nix` keyed off that option), and battery conservation. **Its RTX 4070 is off in the default boot**: no driver, and a udev rule removes the card from the PCI bus, because the proprietary driver's NVPCF ACPI handler kept hard-freezing the machine while idle. NVIDIA/PRIME offload lives in the `nvidia` specialisation, a separate boot-menu entry for gaming. That entry also carries the `WLR_DRM_DEVICES=/dev/dri/card1` pin, `--unsupported-gpu`, and the suspend/resume override that skips `nvidia-sleep.sh`'s `chvt 63` (the suspect for resumes that came back to a dead lock screen); see the comments there. Never pin a `cardN` outside that specialisation, because the DRM card numbering differs between the two boots. `desktop` (Ryzen 7 5800X + Radeon RX 7600 XT) carries amdgpu early-KMS and the RTL8852CE Wi-Fi tuning — including a deliberate **bluetooth-off** stance, since that card's Wi-Fi and BT radios share one antenna. `desktop` also opts **out of idle auto-suspend** (guarded in `modules/home/sway.nix` via `suspendOnIdle`) — S3 resume hangs that machine hard; see the comment there before re-enabling it. Each imports `hardware-configuration.nix` and `../../modules/system/common.nix`, and caps the boot menu at 5 generations.

**`modules/home/`** — Home-manager modules, all imported by `default.nix`:
- `default.nix` — User packages, mako notifications, zoxide, wallpaper symlink, KDE Connect user services (only where the host enables `programs.kdeconnect`)
- `theme.nix` — **The colour palette, for the whole desktop.** Defines `vague`, `moonfly`, `duskfox` and `oxocarbon` (semantic names + a 16-colour terminal palette each), picks one via `active`, and hands it to every other module as the `theme` argument. Re-theming sway, swaylock, wmenu, mako, foot, the bar and the zsh prompt is the one-line `active` change. `common.nix` imports it too, for `console.colors` — the VT palette the tuigreet greeter draws with (kernel params, so that part shows after a reboot)
- `foot.nix` — Foot, the terminal (`terminal` in `sway.nix`, so Mod+Return opens it); colours and font from `theme.nix`
- `sway.nix` — Full Sway WM config (keybindings, colors, bar, outputs, gaps); colours, swaylock and the wmenu flags all come from `theme.nix`
- `neovim.nix` — Enables neovim-nightly; symlinks `nvim/` into `~/.config/nvim`
- `zsh.nix` — Shell config, aliases, PATH setup, prompt (colours from `theme.nix`; the zoxide hook is generated by `programs.zoxide` in `default.nix`)
- `git.nix` — Git identity + diff/merge/rerere config
- `lazygit.nix` — lazygit TUI; difftastic as the default diff renderer, `nvim-remote` edit preset
- `gh.nix` — GitHub CLI. Owns `~/.config/gh/config.yml` and, via `programs.gh.extensions`, the `~/.local/share/gh/extensions` tree — so extensions come from nixpkgs, never `gh extension install`. `gh skill install` stays imperative (skills aren't packaged)
- `xdg.nix` — Declarative `mimeapps.list`; Chrome is the default browser/URL handler
- `android.nix` — Android SDK/NDK for React Native + Expo. Versions are pinned to what the Expo project resolves to — read the comment before touching them
- `meld.nix` — Meld graphical diff/merge tool (dconf settings)
- `rust.nix` — Rust toolchain (`rustc`/`cargo`/`clippy`/`rustfmt`/`rust-analyzer`, from nixpkgs — no rustup), cargo helpers (`cargo-edit`, `cargo-nextest`, `cargo-watch`, `bacon`) and `taplo` for `Cargo.toml`
- `tetrio.nix` — TETR.IO desktop client (unfree). Three toggles at the top of the file: `withTetrioPlus` (third-party cosmetic mod — replaces `app.asar`, builds from source, on), `nativeWayland` (sets `NIXOS_OZONE_WL` for this package only, so the Electron client skips Xwayland and with it the fullscreen-origin bug `Mod+g` game mode works around), and `mesaEgl` — **which is load-bearing on `lenovo-yoga`**: glvnd otherwise hands Electron NVIDIA's `libEGL` while sway composites on the Intel iGPU, so no i915 dmabuf can be imported and the client dies in a GL-context-loss loop without ever drawing a frame. Read the comment before touching it. The `tetrio://` scheme handler lives in `xdg.nix` with the other handlers
- `zellij.nix` — Zellij terminal multiplexer. Takes its theme *name* from `theme.nix`; the `themes {}` KDL blocks are upstream verbatim (per-widget emphasis colours that don't derive from a 7-colour palette) — except `duskfox` and `oxocarbon`, which zellij doesn't ship and are derived (duskfox from nightfox's legacy palette, oxocarbon from the duskfox block with oxocarbon's colours), as their comments say — so a new global theme needs a matching block added here

**`nvim/`** — Neovim config (Lua). Uses `vim.pack` (built-in plugin manager, NixOS Neovim nightly). Loaded in order: `init.lua` → `plugin/10_options.lua` → `20_keymaps.lua` → `30_mini.lua` → `40_plugins.lua`. Powered by `mini.nvim`.

## Key Conventions

- **Theme**: palettes live in `modules/home/theme.nix` and nowhere else — never hardcode hex in a home module, take the `theme` argument. `active` is `oxocarbon` ([nyoom-engineering/oxocarbon.nvim](https://github.com/nyoom-engineering/oxocarbon.nvim); greys are IBM Carbon's): bg `#161616`, surface `#393939`, fg `#d0d0d0`, muted `#8d8d8d`, blue `#78a9ff`, gold `#ff7eb6` (pink — oxocarbon has no yellow), red `#ee5396`. Its ANSI slots are semantic, not upstream's (which puts blue in red) — see the comment in `theme.nix`. Three alternatives stay defined: `duskfox` ([EdenEast/nightfox.nvim](https://github.com/EdenEast/nightfox.nvim), `extra/duskfox/`) — bg `#232136`, surface `#433c59`, fg `#e0def4`, muted `#817c9c`, blue `#569fba`, gold `#f6c177`, red `#eb6f92` — `moonfly` ([bluz71/vim-moonfly-colors](https://github.com/bluz71/vim-moonfly-colors)) — bg `#080808`, surface `#323437`, fg `#bdbdbd`, muted `#949494`, blue `#80a0ff`, gold `#e3c78a`, red `#ff5d5d` and `vague` ([vague-theme/vague.nvim](https://github.com/vague-theme/vague.nvim)) — bg `#141415`, surface `#252530`, fg `#cdcdcd`, muted `#606079`, blue `#6e94b2`, gold `#f3be7c`, love `#d8647e`. `nvim` is themed in `nvim/` (`colorscheme oxocarbon` in `40_plugins.lua`), not here — switch it alongside `active`.
- **`nixpkgs` channel**: `nixos-unstable` (rolling). `home-manager` follows the same nixpkgs to avoid duplicate copies.
- **`stateVersion`**: `"25.11"` — do not change without reading the NixOS docs on state version migration.
- **`networking.hostName` must equal the flake attr name** for that host. The `rebuild` aliases depend on it (see above); breaking the match makes `rebuild` either fail or apply the wrong machine's config.
- **Shared home-manager modules must degrade on hosts that lack the hardware.** `modules/home/` is imported by both hosts, so anything hardware-dependent has to be guarded — the sway status bar tolerates a missing `BAT0`, and `blueman-applet` only autostarts when `osConfig.hardware.bluetooth.enable` is set.
- **Neovim config** lives in `nvim/` (repo root) and is symlinked to `~/.config/nvim` via `xdg.configFile` in `neovim.nix`. Edit files here; changes take effect after `rebuild` or after re-sourcing home-manager.
