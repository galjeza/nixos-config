{ pkgs, ... }:
# Strix — AI pentest agent. Not in nixpkgs: `uv tool install strix-agent`
# (`uv tool upgrade strix-agent` to move it), which lands in ~/.local/bin.
# Model + key live in ~/.strix/cli-config.json.
#
# Everything the config does for it is here: `uv`, the `strix` zsh wrapper and
# the Caido readiness patch. VPN'd scanning now lives in the redteam VM
# (`modules/system/redteam-vm.nix`), where the whole box egresses Mullvad — the
# old host-side `strixvpn` sandbox split has been removed.
{
  home.packages = [ pkgs.uv ];

  programs.zsh.initContent = ''
    # Strix runs on the OpenCode Go subscription, which rejects requests
    # lacking a per-conversation `x-opencode-session` and wants a
    # client-specific User-Agent. Strix only sends static extra headers, so
    # mint a fresh session ID per run here.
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
      STRIX_TELEMETRY=0 \
      LLM_EXTRA_HEADERS="{\"x-opencode-session\":\"$(</proc/sys/kernel/random/uuid)\",\"User-Agent\":\"strix-agent\"}" \
        command strix --config "$cfg" "$@"
      local rc=$?
      rm -f "$cfg"
      return $rc
    }
  '';

  # Caido readiness patch, auto-imported via PYTHONPATH from the strix()
  # wrapper above. Its own (otherwise empty) dir is the PYTHONPATH entry so
  # Python picks up *only* this sitecustomize.py, nothing else of ours.
  xdg.configFile."strix/pythonpath/sitecustomize.py".source = ./strix-caido-readiness.py;
}
