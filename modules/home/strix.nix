{ pkgs, ... }:
# Strix — AI pentest agent. Not in nixpkgs: `uv tool install strix-agent`
# (`uv tool upgrade strix-agent` to move it), which lands in ~/.local/bin.
# The model/provider is chosen by the `strix` wrapper below (STRIX_PROVIDER,
# default opencode/DeepSeek-V4.1-Flash); API keys come from ~/.config/secrets/env, never
# from the repo. ~/.strix/cli-config.json holds only non-secret run defaults.
#
# Everything the config does for it is here: `uv`, the `strix` zsh wrapper and
# the Caido readiness patch. VPN'd scanning now lives in the redteam VM
# (`modules/system/redteam-vm.nix`), where the whole box egresses Mullvad — the
# old host-side `strixvpn` sandbox split has been removed.
{
  home.packages = [ pkgs.uv ];

  programs.zsh.initContent = ''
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
    # Provider selector. Strix runs ONE model per invocation (LiteLLM under the
    # hood), so "multiple providers" = a switch, not fallback/load-balancing:
    #   STRIX_PROVIDER=opencode  (default) OpenCode Go (DeepSeek-V4.1-Flash)
    #   STRIX_PROVIDER=zai                 z.ai GLM Coding Plan
    #   STRIX_MODEL=glm-5.4      (zai only) flagship z.ai model for harder runs
    #   STRIX_ACCOUNT=a|b        (opencode only) which pooled OpenCode sub
    # Keys live in ~/.config/secrets/env (export ZAI_API_KEY / OPENCODE_API_KEY),
    # sourced by zsh.nix — never in the repo or the nix store. Each branch sets
    # STRIX_LLM itself, so the stored cli-config model is irrelevant and the two
    # providers never bleed into each other (env wins; Strix drops the stale
    # connection when model/base/key change — see config/loader.py).
    strix() {
      local cfg provider model pp rc
      pp="$HOME/.config/strix/pythonpath''${PYTHONPATH:+:$PYTHONPATH}"
      provider="''${STRIX_PROVIDER:-opencode}"
      cfg=$(mktemp --tmpdir strix-config.XXXXXX.json) || return 1
      cp ~/.strix/cli-config.json "$cfg" 2>/dev/null || echo '{"env":{}}' >"$cfg"
      case "$provider" in
        zai)
          # GLM Coding Plan over its OpenAI-compatible *coding* endpoint (any
          # other base URL errors "1113 Insufficient Balance" AND still deducts).
          # z.ai supports only chat-completions, so pin it. glm-5.3-flash is the
          # default (cheapest on the 5h/weekly cap, 50%-off promo to 2026-12-24);
          # STRIX_MODEL=glm-5.4 steps up to the flagship for harder exploitation.
          # No x-opencode-session header here — that's opencode-only.
          model="''${STRIX_MODEL:-glm-5.3-flash}"
          if [ -z "''${ZAI_API_KEY:-}" ]; then
            echo "strix: ZAI_API_KEY not set — add 'export ZAI_API_KEY=...' to ~/.config/secrets/env (or run with STRIX_PROVIDER=opencode)." >&2
            rm -f "$cfg"; return 1
          fi
          PYTHONPATH="$pp" \
          STRIX_TELEMETRY=0 \
          STRIX_LLM="openai/$model" \
          STRIX_API_TYPE=chat_completions \
          LLM_API_BASE="https://api.z.ai/api/coding/paas/v4" \
          LLM_API_KEY="$ZAI_API_KEY" \
            command strix --config "$cfg" "$@"
          rc=$?
          ;;
        opencode)
          # OpenCode Go (DeepSeek-V4.1-Flash). TWO subscriptions pooled MANUALLY:
          # STRIX_ACCOUNT=a (default) | b picks which key — run two scans at once
          # (one per account, separate quotas), or flip when one hits its
          # 5h/weekly limit. Keys: OPENCODE_API_KEY_A / _B in secrets/env (falls
          # back to a bare OPENCODE_API_KEY for account a). OpenCode Go rejects
          # requests without a per-conversation x-opencode-session + a
          # client-specific User-Agent, so mint a fresh session id per run.
          local acct key
          acct="''${STRIX_ACCOUNT:-a}"
          case "$acct" in
            a) key="''${OPENCODE_API_KEY_A:-''${OPENCODE_API_KEY:-}}" ;;
            b) key="''${OPENCODE_API_KEY_B:-}" ;;
            *) echo "strix: unknown STRIX_ACCOUNT '$acct' (use: a | b)." >&2; rm -f "$cfg"; return 1 ;;
          esac
          if [ -z "$key" ]; then
            echo "strix: no OpenCode key for account '$acct' — set OPENCODE_API_KEY_A / _B in ~/.config/secrets/env." >&2
            rm -f "$cfg"; return 1
          fi
          PYTHONPATH="$pp" \
          STRIX_TELEMETRY=0 \
          STRIX_LLM="opencode_go/deepseek-v4.1-flash" \
          OPENCODE_API_KEY="$key" \
          LLM_EXTRA_HEADERS="{\"x-opencode-session\":\"$(</proc/sys/kernel/random/uuid)\",\"User-Agent\":\"strix-agent\"}" \
            command strix --config "$cfg" "$@"
          rc=$?
          ;;
        *)
          echo "strix: unknown STRIX_PROVIDER '$provider' (use: zai | opencode)." >&2
          rm -f "$cfg"; return 1
          ;;
      esac
      rm -f "$cfg"
      return $rc
    }
  '';

  # Caido readiness patch, auto-imported via PYTHONPATH from the strix()
  # wrapper above. Its own (otherwise empty) dir is the PYTHONPATH entry so
  # Python picks up *only* this sitecustomize.py, nothing else of ours.
  xdg.configFile."strix/pythonpath/sitecustomize.py".source = ./strix-caido-readiness.py;
}
