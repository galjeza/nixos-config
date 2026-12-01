{ pkgs, theme, ... }:
let
  c = theme.colors;

  # Where this flake is checked out, as the *shell* sees it — the rebuild
  # aliases below run inside zsh, so this stays a literal "$HOME/..." rather
  # than the expanded home-manager path.
  flakeDir = "$HOME/nixos-config";
  nixosRebuild = action: "sudo nixos-rebuild ${action} --flake ${flakeDir}";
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
      PRISMA_QUERY_ENGINE_LIBRARY = "${pkgs.prisma-engines}/lib/libquery_engine.node";
      PRISMA_QUERY_ENGINE_BINARY = "${pkgs.prisma-engines}/bin/query-engine";
      PRISMA_SCHEMA_ENGINE_BINARY = "${pkgs.prisma-engines}/bin/schema-engine";
    };

    envExtra = ''
      path=(
        $HOME/.opencode/bin
        $HOME/.local/bin
        $HOME/bin
        $HOME/go/bin
        $HOME/.cargo/bin
        $HOME/.local/share/pnpm
        $HOME/.local/share/npm/bin
        $path
      )

      [[ -f $HOME/.cargo/env ]] && source $HOME/.cargo/env

      # Per-machine secrets (GH_TOKEN, etc). NOT tracked in nix-config.
      [[ -f $HOME/.config/secrets/env ]] && source $HOME/.config/secrets/env
    '';

    # `zoxide init zsh` is emitted by programs.zoxide (default.nix), not here.
    initContent = ''
      setopt inc_append_history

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

      # Strix (AI pentest agent; `uv tool install strix-agent`, model + key in
      # ~/.strix/cli-config.json) runs on the OpenCode Go subscription, which
      # rejects requests lacking a per-conversation `x-opencode-session` and
      # wants a client-specific User-Agent. Strix only sends static extra
      # headers, so mint a fresh session ID per run here.
      #
      # Each run gets its OWN throwaway config copy via `--config`. On exit Strix
      # rewrites its config file (persist_current) to save the env it ran with,
      # which would bake this run's one-off session header into the shared file.
      # That stale header is poison: it is stored as a JSON *string*, so the next
      # plain `strix` fails to even load settings (pydantic wants a dict), and two
      # runs exiting at once race on the same file and can corrupt it — breaking
      # ALL future runs. Pointing each run at a private copy keeps the real
      # ~/.strix/cli-config.json pristine, makes concurrent runs safe, and removes
      # the need for any post-run cleanup. No docker reaping either: Strix tears
      # down its own sandbox container on exit (runner.py, cleanup_on_exit) and
      # only ever reuses a container by exact id on `--resume`, never a stray one,
      # so stopped containers are inert garbage — `docker container prune` on a
      # rainy day, not before every run (which also races a concurrent run's
      # still-starting sandbox).
      #
      # PYTHONPATH points at a dir holding only our sitecustomize.py (provisioned
      # by xdg.configFile below), which Python auto-imports at startup. It widens
      # Caido's host-side readiness window: the default ~25s probe is sometimes
      # missed under the scan-startup storm and the failure is cached for the whole
      # scan, killing the proxy for hours. No Strix version exposes a knob for it,
      # and loading the patch this way survives `uv tool upgrade`. See the file's
      # header for the full story.
      strix() {
        local cfg
        cfg=$(mktemp --tmpdir strix-config.XXXXXX.json) || return 1
        cp ~/.strix/cli-config.json "$cfg" 2>/dev/null || echo '{"env":{}}' >"$cfg"
        PYTHONPATH="$HOME/.config/strix/pythonpath''${PYTHONPATH:+:$PYTHONPATH}" \
        LLM_EXTRA_HEADERS="{\"x-opencode-session\":\"$(</proc/sys/kernel/random/uuid)\",\"User-Agent\":\"strix-agent\"}" \
          command strix --config "$cfg" "$@"
        local rc=$?
        rm -f "$cfg"
        return $rc
      }

      # strixvpn: run a scan with the sandbox routed through Mullvad (see
      # modules/system/strix-vpn.nix, lenovo-yoga only). Rotates to a fresh
      # random exit IP first, then runs the normal strix() with the VPN docker
      # network — so the target sees a Mullvad IP while OpenCode (host-side)
      # stays on the real connection. Pin a country with STRIX_VPN_COUNTRY=at.
      # Degrades cleanly on hosts without the VPN module.
      strixvpn() {
        if ! command -v strix-vpn-rotate >/dev/null; then
          echo "strixvpn: VPN not configured on this host (lenovo-yoga only)" >&2
          return 1
        fi
        sudo strix-vpn-rotate "''${STRIX_VPN_COUNTRY:-}" || return 1
        # Fail-closed preflight: send a real packet over the strix-vpn network and
        # refuse to launch unless it comes back as a Mullvad exit IP. The
        # killswitch already drops sandbox traffic when the tunnel is down, so a
        # leak is structurally impossible — this also catches a misconfigured or
        # stopped strix-vpn.service, and prints the confirmed exit for every run.
        local probe
        probe=$(docker run --rm --network strix-vpn curlimages/curl:8.11.1 \
                  -s --max-time 20 https://am.i.mullvad.net/json 2>/dev/null)
        if ! printf '%s' "$probe" | grep -q '"mullvad_exit_ip":true'; then
          echo "strixvpn: ABORT — sandbox is NOT confirmed on Mullvad; refusing to launch." >&2
          echo "  probe: ''${probe:-<no response>}" >&2
          return 1
        fi
        echo "strixvpn: exit confirmed -> $(printf '%s' "$probe" \
          | grep -o '\"mullvad_exit_ip_hostname\":\"[^\"]*\"' | cut -d'\"' -f4) (mullvad)"
        ( export STRIX_DOCKER_SANDBOX_NETWORK=strix-vpn; strix "$@" )
      }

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
      rebuild = nixosRebuild "switch";
      rebuild-test = nixosRebuild "test";
      rebuild-boot = nixosRebuild "boot";

      rebuild-update = "nix flake update --flake ${flakeDir} && ${nixosRebuild "switch"}";

      playwright-shell = "nix shell github:pietdevries94/playwright-web-flake#playwright-test";

      # Lime DB tunnels (~/Projects/lime-booking/docs/db-tunnel-setup.md): the
      # RDS host on 127.0.0.1:3307 until Ctrl+C; one at a time, same port.
      db-prod = "clime db-tunnel --hosts --local-port 3307";
      db-sharkfin = "clime db-tunnel --hosts --profile sharkfin-account --env sharkfin --local-port 3307";
    };
  };

  # Caido readiness patch for Strix, auto-imported via PYTHONPATH from the
  # strix() wrapper above. Its own (otherwise empty) dir is the PYTHONPATH entry
  # so Python picks up *only* this sitecustomize.py, nothing else of ours.
  xdg.configFile."strix/pythonpath/sitecustomize.py".source = ./strix-caido-readiness.py;
}
