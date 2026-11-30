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
      strix() {
        # Reap dead sandbox containers before each run. A failed Caido bootstrap
        # (health probe gives up after 5 attempts before Caido's API is up, esp.
        # under load) leaves a container whose caido-cli listens on 48080 but has
        # no project, so every proxied request returns the ~9KB Caido error page
        # ("Repository operation failed / Could not acquire a connection to the
        # database"). These never self-clean and pile up (often OOM-killed, exit
        # 137). Only non-running ones are removed, so a live scan is untouched.
        if command -v docker >/dev/null; then
          # Match the image by name (any tag: 1.3.0, 1.4.1, ...) since the
          # --filter ancestor= filter only matches an exact name:tag or image id.
          local dead
          dead=$(docker ps -a --filter status=exited --filter status=dead --filter status=created \
                   --format '{{.ID}} {{.Image}}' 2>/dev/null \
                   | awk '/usestrix\/strix-sandbox/ {print $1}')
          [[ -n "$dead" ]] && echo "$dead" | xargs docker rm -f >/dev/null 2>&1
        fi
        LLM_EXTRA_HEADERS="{\"x-opencode-session\":\"$(</proc/sys/kernel/random/uuid)\",\"User-Agent\":\"strix-agent\"}" \
          command strix "$@"
        local rc=$?
        # Strix persists every env var it saw into ~/.strix/cli-config.json, which
        # would bake in this run's one-off session header: a stale value that also
        # crashes a bare (non-wrapped) `strix`, since the loader won't re-parse the
        # JSON string. Drop it again so the file only ever holds real settings.
        python3 -c 'import json, os; p = os.path.expanduser("~/.strix/cli-config.json"); d = json.load(open(p)); (json.dump(d, open(p, "w"), indent=2) if d.get("env", {}).pop("LLM_EXTRA_HEADERS", None) is not None else None)' 2>/dev/null
        return $rc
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
}
