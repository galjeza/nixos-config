{ pkgs, theme, ... }:
let
  c = theme.colors;

  # Where this flake is checked out, as the *shell* sees it — the rebuild
  # aliases below run inside zsh, so this stays a literal "$HOME/..." rather
  # than the expanded home-manager path.
  flakeDir = "$HOME/nixos-config";

  # `rebuild`/`rebuild-test` must stay in the booted specialisation. A plain
  # `nixos-rebuild switch` activates the base toplevel, which drops you OUT of a
  # booted specialisation (on lenovo-yoga that is `nvidia`: the NVIDIA driver,
  # the Ollama GPU-wake ExecStartPre, the EGL pins) until the next reboot.
  # Detect the booted specialisation from its nixos tag — a specialisation sets
  # system.nixos.tags = [ "<name>" ], which prepends "<name>-" to nixos-version,
  # while base and desktop versions start with a digit — and re-pass it as
  # --specialisation. Each specialisation must tag itself with its own name for
  # this to fire; where there is none (desktop, yoga base) the substitution is
  # empty and this is a plain switch. `boot` stays plain: it only stages the
  # next boot, which already defaults to the nvidia entry.
  bootedSpecFlag = ''$(v=$(cat /run/booted-system/nixos-version 2>/dev/null); f=''${v%%-*}; case "$f" in [0-9]*|"") ;; *) printf -- "--specialisation %s" "$f" ;; esac)'';
  nixosRebuild = action: "sudo nixos-rebuild ${action} --flake ${flakeDir}";
  nixosRebuildSpec = action: "sudo nixos-rebuild ${action} ${bootedSpecFlag} --flake ${flakeDir}";

  # Red-team attack VM (modules/system/redteam-vm.nix). build-vm needs NO sudo,
  # and its writable overlay (ops.qcow2) + `result` symlink + console log live in
  # ~/ops — which is a LUKS2 vault (ops-init/ops-open below), so the VM never
  # writes to the host's plaintext ext4 and an engagement is wiped by destroying
  # the key (ops-wipe), not by an unlink that leaves recoverable blocks.
  opsDir = "$HOME/ops";
  buildVm = "nixos-rebuild build-vm --flake ${flakeDir}#redteam-vm";

  # Headless VM access. The box is reachable at host 127.0.0.1:2222 -> guest :22
  # (forwardPorts in redteam-vm.nix). It's a disposable VM with a host key that
  # changes on `vm-reset`, so skip known_hosts entirely rather than nag.
  sshOpts = "-p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR";
  # X11 forwarding (`-Y`) is always on, so a GUI app in the VM (Firefox) can draw
  # on your sway desktop whenever you want — just `firefox &` inside the box. (No
  # overhead when unused; the channel only carries pixels once a window opens.)
  sshVm = "ssh -Y ${sshOpts} operator@localhost";
  # Boot headless and fully detached (setsid), console -> ~/ops/vm.log, so the
  # terminal is free and QEMU survives this shell. Then wait for guest sshd.
  # zsh has no /dev/tcp, so the port probe runs in bash (always present on NixOS).
  # Refuse to build/boot the VM without a usable Mullvad account number. The VM
  # would boot anyway, but its mullvad-setup only logs the problem to the
  # guest journal and the lockdown keeps egress shut, so you'd land in a box
  # where nothing connects and no visible reason why. Mullvad account numbers
  # are 16 digits; the guest strips non-digits the same way (redteam-vm.nix).
  vmPreflight = pkgs.writeShellScript "vm-preflight" ''
    f="$HOME/.config/redteam/secrets/mullvad-account"
    if [ ! -r "$f" ]; then
      echo "vm: no Mullvad account number at $f" >&2
      echo "    The VM can't connect without it (its killswitch blocks all traffic), so it was not started." >&2
      echo "    Fix:  mkdir -p ~/.config/redteam/secrets && echo <16-digit number> > $f && chmod 600 $f" >&2
      echo "    (the number is in the Mullvad app, or: mullvad account get)" >&2
      exit 1
    fi
    n=$(tr -dc '0-9' < "$f")
    if [ "''${#n}" -ne 16 ]; then
      echo "vm: $f doesn't hold a Mullvad account number (expected 16 digits, found ''${#n}), so the VM was not started." >&2
      echo "    Check it against the Mullvad app, or: mullvad account get" >&2
      exit 1
    fi
  '';
  # Host end of the VM's clipboard bridge (clipcopy/clippaste in redteam-vm.nix):
  # QEMU runs this per connection to 10.0.2.102:7777 in the guest, with the
  # socket as stdin/stdout. It inherits the `vm` shell's Wayland environment;
  # the defaults cover a launch from somewhere without it.
  vmClipHost = pkgs.writeShellScript "vm-clip-host" ''
    export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    export WAYLAND_DISPLAY="''${WAYLAND_DISPLAY:-wayland-1}"
    read -r op
    case "$op" in
      copy) exec ${pkgs.wl-clipboard}/bin/wl-copy --type text/plain >/dev/null 2>&1 ;;
      paste) exec ${pkgs.wl-clipboard}/bin/wl-paste --no-newline --type text 2>/dev/null ;;
    esac
  '';
  # Appended to the VM's -netdev by its launcher; the address must match
  # clipAddr/clipPort in redteam-vm.nix.
  vmClipNetOpts = "guestfwd=tcp:10.0.2.102:7777-cmd:${vmClipHost}";
  vmUp = "( cd ${opsDir} && QEMU_NET_OPTS=${vmClipNetOpts} setsid ./result/bin/run-ops-vm </dev/null >${opsDir}/vm.log 2>&1 & ) && echo 'ops VM booting (log: ${opsDir}/vm.log)…' && bash -c 'for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/2222) 2>/dev/null && exec 3>&- && exit 0; sleep 1; done; exit 1'";

  # ── Encrypted ops vault ─────────────────────────────────────────────────────
  # ~/ops lives on a sparse LUKS2 container (~/ops.img), so everything the attack
  # VM persists — the ops.qcow2 overlay, /loot-equivalent findings (there is no
  # host share any more), the console log — is encrypted at rest and NEVER
  # touches the host's plaintext ext4. Wiping an engagement is `ops-wipe`, which
  # erases the LUKS keyslots (master key gone ⇒ data cryptographically
  # unrecoverable, instantly, regardless of SSD wear-levelling) and removes the
  # image — unlike `rm`, which only unlinks and leaves recoverable blocks.
  # The image is sparse (truncate, not fallocate), so like the qcow2 it only
  # costs host disk as it fills. Needs passwordless sudo (common.nix) for
  # cryptsetup/mount; the passphrase is prompted and never stored.
  # `vm`/`vm-build` call the `ensure` subcommand automatically, so the common
  # path needs no manual step: first `vm` creates the vault (asks you to set a
  # passphrase), later `vm`s after a host reboot just ask to unlock it. The
  # explicit aliases stay for control:
  #   ops-init    create + format + open + mount the vault (what `ensure` auto-runs)
  #   ops-open    open + mount an existing vault (what `ensure` auto-runs if locked)
  #   ops-close   unmount + lock (VM must be stopped first)
  #   ops-wipe    the full "delete": if the VM is up it first logs out of Mullvad
  #               (revokes the device, frees a slot) + powers off, THEN erases the
  #               LUKS key + removes the image — unrecoverable. Run it on a
  #               RUNNING VM (don't vm-stop first) so the device gets revoked; a
  #               device left on a stopped-then-wiped box must be revoked on
  #               account.mullvad.net.
  #   ops-status  show image size / open / mounted state
  opsVault = pkgs.writeShellScript "ops-vault" ''
    set -euo pipefail
    img="$HOME/ops.img"
    mnt="${opsDir}"
    map="ops"
    size="''${OPS_VAULT_SIZE:-55G}"
    cs=${pkgs.cryptsetup}/bin/cryptsetup
    is_mounted() { ${pkgs.util-linux}/bin/mountpoint -q "$mnt"; }
    is_open() { [ -e "/dev/mapper/$map" ]; }
    case "''${1:-}" in
      init)
        [ -e "$img" ] && { echo "ops-vault: $img already exists — ops-open it, or ops-wipe to destroy it first." >&2; exit 1; }
        is_mounted && { echo "ops-vault: $mnt is already a mountpoint." >&2; exit 1; }
        if [ -d "$mnt" ] && [ -n "$(${pkgs.coreutils}/bin/ls -A "$mnt" 2>/dev/null)" ]; then
          echo "ops-vault: $mnt exists and is not empty — move it aside first (the vault mounts over an empty dir)." >&2; exit 1
        fi
        ${pkgs.coreutils}/bin/truncate -s "$size" "$img"
        chmod 600 "$img"
        echo "ops-vault: formatting $img — at the confirm prompt type YES in CAPITALS, then choose a strong passphrase (it is the ONLY way to open the vault)."
        # If luksFormat is aborted (e.g. lowercase 'yes') or fails, don't leave a
        # half-made unformatted image behind — that wedges the next ensure/open.
        if ! sudo "$cs" luksFormat --type luks2 "$img"; then
          rm -f "$img"
          echo "ops-vault: format did not complete — removed the empty $img. Re-run \`vm\` (or ops-init) and type YES in CAPITALS at the confirm prompt." >&2
          exit 1
        fi
        sudo "$cs" open "$img" "$map"
        sudo ${pkgs.e2fsprogs}/bin/mkfs.ext4 -q "/dev/mapper/$map"
        ${pkgs.coreutils}/bin/mkdir -p "$mnt"
        sudo ${pkgs.util-linux}/bin/mount "/dev/mapper/$map" "$mnt"
        sudo ${pkgs.coreutils}/bin/chown "$(id -un):$(id -gn)" "$mnt"
        echo "ops-vault: ready at $mnt — now run \`vm\`."
        ;;
      open)
        [ -e "$img" ] || { echo "ops-vault: no vault at $img — run ops-init first." >&2; exit 1; }
        is_mounted && { echo "ops-vault: already open at $mnt."; exit 0; }
        is_open || sudo "$cs" open "$img" "$map"
        ${pkgs.coreutils}/bin/mkdir -p "$mnt"
        sudo ${pkgs.util-linux}/bin/mount "/dev/mapper/$map" "$mnt"
        echo "ops-vault: opened at $mnt."
        ;;
      close)
        if is_mounted; then
          sudo ${pkgs.util-linux}/bin/umount "$mnt" || { echo "ops-vault: $mnt is busy — stop the VM first (vm-stop)." >&2; exit 1; }
        fi
        is_open && sudo "$cs" close "$map" || true
        echo "ops-vault: closed."
        ;;
      wipe)
        [ -e "$img" ] || { echo "ops-vault: no vault at $img — nothing to wipe."; exit 0; }
        echo "This DESTROYS the ops vault's key: every byte the VM wrote becomes permanently unrecoverable."
        printf 'Type WIPE to confirm: '
        read -r ans
        [ "$ans" = "WIPE" ] || { echo "aborted."; exit 1; }
        # Revoke the VM's Mullvad device BEFORE erasing. The device's key lives
        # inside the vault we're about to destroy, so `mullvad account logout`
        # (which removes the device from the account and frees a slot) only works
        # while the VM is still up — once the vault is gone it can only be revoked
        # on account.mullvad.net. So: if the VM is running, log out + power it off
        # here; if it's already stopped, warn that the slot will be orphaned.
        if ${pkgs.procps}/bin/pgrep -f ops.qcow2 >/dev/null 2>&1; then
          echo "ops-vault: revoking the VM's Mullvad device (logout) — enter the VM password (operator) if asked…"
          ${sshVm} 'mullvad account logout' \
            && echo "ops-vault: Mullvad device revoked (slot freed)." \
            || echo "ops-vault: WARNING — logout failed; revoke this device yourself at account.mullvad.net." >&2
          ${sshVm} 'sudo poweroff' >/dev/null 2>&1 || true
          sleep 2
          ${pkgs.procps}/bin/pkill -f ops.qcow2 2>/dev/null || true
          sleep 1
        else
          echo "ops-vault: NOTE — VM is not running, so its Mullvad device can't be auto-revoked (its key was inside the vault). If this engagement registered one, revoke it at account.mullvad.net." >&2
        fi
        if is_mounted; then
          sudo ${pkgs.util-linux}/bin/umount "$mnt" || { echo "ops-vault: $mnt is busy — stop the VM first (vm-stop)." >&2; exit 1; }
        fi
        is_open && sudo "$cs" close "$map" || true
        sudo "$cs" luksErase --batch-mode "$img"
        rm -f "$img"
        echo "ops-vault: key erased + image removed — the engagement's data is gone."
        ;;
      status)
        if [ -e "$img" ]; then echo "image:   $img ($(${pkgs.coreutils}/bin/du -h "$img" | ${pkgs.coreutils}/bin/cut -f1) on disk)"; else echo "image:   none (run ops-init)"; fi
        is_open && echo "mapping: open (/dev/mapper/$map)" || echo "mapping: closed"
        if is_mounted; then echo "mount:   mounted at $mnt"; ${pkgs.coreutils}/bin/df -h "$mnt" | ${pkgs.coreutils}/bin/tail -1; else echo "mount:   not mounted"; fi
        ;;
      ensure)
        # Called by `vm`/`vm-build`: make the vault ready, interactively if
        # needed (cryptsetup prompts on this tty), so the VM never writes to the
        # host's plaintext disk. No vault yet ⇒ create one; locked ⇒ open it;
        # already mounted ⇒ nothing to do.
        if [ ! -e "$img" ]; then
          echo "ops-vault: no vault yet — creating one now (you'll set a passphrase)."
          exec "$0" init
        elif ! is_mounted; then
          echo "ops-vault: vault is locked — opening it."
          exec "$0" open
        fi
        ;;
      *)
        echo "usage: ops-vault {init|open|close|wipe|status}" >&2; exit 1
        ;;
    esac
  '';
in
{
  programs.zsh = {
    enable = true;
    autosuggestion = {
      enable = true;
      # Not the default colour 8: canonical Solarized puts the background in
      # bright black, which would make suggestions invisible.
      highlight = "fg=#${c.muted}";
    };
    syntaxHighlighting.enable = true;

    history = {
      path = "$HOME/.zsh_history";
      size = 10000;
      save = 10000;
      ignoreDups = true;
      share = true;
    };

    sessionVariables = {
      PNPM_HOME = "$HOME/.local/share/pnpm";
      # npm's default global prefix is the nodejs store path (read-only), so
      # `npm install -g` (e.g. Lime's `pnpm run install-clime`) needs its own.
      NPM_CONFIG_PREFIX = "$HOME/.local/share/npm";
      PRISMA_SCHEMA_ENGINE_BINARY = "${pkgs.prisma-engines}/bin/schema-engine";
    };

    envExtra = ''
      path=(
        $HOME/.local/bin
        $HOME/.cargo/bin
        $HOME/.local/share/pnpm
        $HOME/.local/share/npm/bin
        $path
      )

      # Per-machine secrets (GH_TOKEN, etc). NOT tracked in nix-config.
      [[ -f $HOME/.config/secrets/env ]] && source $HOME/.config/secrets/env
    '';

    # `zoxide init zsh` is emitted by programs.zoxide (default.nix), not here.
    initContent = ''
      # Ctrl-X Ctrl-E: edit the current command line in $EDITOR (bash has
      # this built in; zsh ships the widget but leaves it unbound). Bound in
      # viins too, since zsh picks the vi keymap because EDITOR=nvim.
      autoload -Uz edit-command-line
      zle -N edit-command-line
      bindkey -M emacs '^X^E' edit-command-line
      bindkey -M viins '^X^E' edit-command-line
      bindkey -M vicmd 'v' edit-command-line

      # Prompt: user@host:~/path on branch* >   (colours from 'theme.nix')
      autoload -Uz vcs_info
      precmd_vcs_info() { vcs_info }
      precmd_functions+=( precmd_vcs_info )
      setopt prompt_subst
      zstyle ':vcs_info:*' enable git
      zstyle ':vcs_info:git:*' check-for-changes true
      zstyle ':vcs_info:git:*' unstagedstr '*'
      zstyle ':vcs_info:git:*' stagedstr '+'
      zstyle ':vcs_info:git:*' formats ' %F{#${c.muted}}on%f %F{#${c.gold}}%b%F{#${c.red}}%u%c%f'
      zstyle ':vcs_info:git:*' actionformats ' %F{#${c.muted}}on%f %F{#${c.gold}}%b|%a%F{#${c.red}}%u%c%f'
      PROMPT='%n@%m:%F{#${c.blue}}%~/%f''${vcs_info_msg_0_}
      > '
    '';

    shellAliases = {
      vim = "nvim";
      vi = "nvim";
      im = "nvim";
      zj = "zellij";

      # NixOS rebuild helpers. No `#target` on purpose: nixos-rebuild defaults
      # to nixosConfigurations.<hostname>, and every host in this flake sets
      # networking.hostName to its own attr name (lenovo-yoga, desktop). So the
      # same alias does the right thing on every machine instead of applying
      # the laptop's config to the desktop.
      # Note: /etc/nixos is not a flake checkout here.
      rebuild = nixosRebuildSpec "switch";
      rebuild-test = nixosRebuildSpec "test";
      rebuild-boot = nixosRebuild "boot";

      rebuild-update = "nix flake update --flake ${flakeDir} && ${nixosRebuildSpec "switch"}";

      # Attack-VM helpers (mirror the rebuild family). The VM is HEADLESS: these
      # boot it detached in the background (console -> ~/ops/vm.log) and drop you
      # straight into an SSH session — no QEMU GUI window, no log spam, and the
      # box keeps running after you log out (reconnect with `vm-ssh`).
      #   vm        (re)build onto the SAME disk + boot + ssh in. Config changes
      #             apply; overlay state (Strix install, editor, etc.) is kept.
      #   vm-build  build only, don't boot.
      #   vm-ssh    reconnect to the running box (X11 forwarded — `firefox &`
      #             pops a GUI browser that renders here but runs in the VM).
      #   vm-stop   power it off (graceful, with a hard-kill fallback).
      #   vm-reset  wipe the overlay for a pristine box next boot (stays in the
      #             same vault; to destroy the whole engagement use ops-wipe).
      # `vm`/`vm-build` first run `ops-vault ensure`, which auto-creates the LUKS
      # vault the first time (prompts a passphrase) or opens it if it's locked
      # (prompts the passphrase), so ~/ops is always an encrypted mount before the
      # VM writes anything — no manual ops-init/ops-open needed for the common
      # path. Also needs ~/.config/redteam/secrets (mullvad-account + env) — see
      # the header of redteam-vm.nix; `vm` refuses without a valid mullvad-account
      # (vmPreflight above). The ops-* aliases below stay for explicit control.
      # Raise THIS shell's fd ceiling before boot so virtiofsd — which holds one
      # host fd per /nix/store inode the guest references — doesn't exhaust the
      # default ~524k during a heavy Strix scan (symptom: the guest can't open
      # any store file, every binary dies "Error 23 / cannot open shared object",
      # ssh logins hang). The VM + virtiofsd inherit the raised limit; the kernel
      # cap it climbs to is fs.nr_open (common.nix). `|| true` keeps `vm` working
      # on a host without that sysctl yet.
      vm = "sudo ${pkgs.util-linux}/bin/prlimit --pid $$ --nofile=4194304:8388608 2>/dev/null || true; ${opsVault} ensure && ${vmPreflight} && ( cd ${opsDir} && ${buildVm} ) && ${vmUp} && ${sshVm}";
      vm-build = "${opsVault} ensure && ( cd ${opsDir} && ${buildVm} )";
      # Connect straight into the VM's persistent zellij session "main"
      # (attach-or-create). `-t` forces a TTY so zellij runs.
      vm-ssh = "ssh -Y -t ${sshOpts} operator@localhost 'zellij attach -c main'";
      vm-stop = "${sshVm} 'sudo poweroff' 2>/dev/null; sleep 1; pkill -f ops.qcow2 2>/dev/null; echo 'ops VM stopped'";
      vm-reset = "rm -f ${opsDir}/ops.qcow2 ${opsDir}/vm.log && echo 'wiped ops.qcow2 + vm.log — next run is a fresh box (vault kept; ops-wipe destroys it)'";

      # Encrypted ops vault for the attack VM (opsVault above). ops-wipe is the
      # real "delete the VM" — it destroys the LUKS key, so the data is gone and
      # unrecoverable, not merely unlinked.
      ops-init = "${opsVault} init";
      ops-open = "${opsVault} open";
      ops-close = "${opsVault} close";
      ops-wipe = "${opsVault} wipe";
      ops-status = "${opsVault} status";

      playwright-shell = "nix shell github:pietdevries94/playwright-web-flake#playwright-test";

      # Lime DB tunnels (~/Projects/lime-booking/docs/db-tunnel-setup.md): the
      # RDS host on 127.0.0.1:3307 until Ctrl+C; one at a time, same port.
      db-prod = "clime db-tunnel --hosts --local-port 3307";
      db-sharkfin = "clime db-tunnel --hosts --profile sharkfin-account --env sharkfin --local-port 3307";
    };
  };
}
