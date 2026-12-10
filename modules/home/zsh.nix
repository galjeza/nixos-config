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
  # and its writable overlay (ops.qcow2) + `result` symlink live in ~/ops.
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
in
{
  programs.zsh = {
    enable = true;
    autosuggestion.enable = true;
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
      #   vm-reset  wipe the overlay for a pristine box next boot.
      # Needs ~/.config/redteam/secrets set up first (mullvad-account + env) —
      # see the header of redteam-vm.nix. `vm` refuses to start without a valid
      # mullvad-account (vmPreflight above).
      vm = "${vmPreflight} && ( mkdir -p ${opsDir}/tools && cd ${opsDir} && ${buildVm} ) && ${vmUp} && ${sshVm}";
      vm-build = "( mkdir -p ${opsDir}/tools && cd ${opsDir} && ${buildVm} )";
      vm-ssh = sshVm;
      vm-stop = "${sshVm} 'sudo poweroff' 2>/dev/null; sleep 1; pkill -f ops.qcow2 2>/dev/null; echo 'ops VM stopped'";
      vm-reset = "rm -f ${opsDir}/ops.qcow2 && echo 'wiped ops.qcow2 — next run is a fresh box'";

      playwright-shell = "nix shell github:pietdevries94/playwright-web-flake#playwright-test";

      # Lime DB tunnels (~/Projects/lime-booking/docs/db-tunnel-setup.md): the
      # RDS host on 127.0.0.1:3307 until Ctrl+C; one at a time, same port.
      db-prod = "clime db-tunnel --hosts --local-port 3307";
      db-sharkfin = "clime db-tunnel --hosts --profile sharkfin-account --env sharkfin --local-port 3307";
    };
  };
}
