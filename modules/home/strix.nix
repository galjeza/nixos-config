{ pkgs, ... }:
# Strix — AI pentest agent. Not in nixpkgs: `uv tool install strix-agent`
# (`uv tool upgrade strix-agent` to move it), which lands in ~/.local/bin.
# Model + key live in ~/.strix/cli-config.json.
#
# Everything the config does for it is here: `uv`, the two zsh wrappers and the
# Caido readiness patch. The system half of `strixvpn` — the Mullvad-routed
# sandbox network — is 'modules/system/strix-vpn.nix' (lenovo-yoga only).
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
        | grep -o '"mullvad_exit_ip_hostname":"[^"]*"' | cut -d'"' -f4) (mullvad)"
      # DNS-leak preflight — fail CLOSED. TCP egress being tunneled is NOT
      # enough: on the strix-vpn docker net the container's embedded resolver
      # (127.0.0.11) forwards upstream from the HOST netns, so lookups leak to
      # the real ISP resolver unless the sandbox is given an explicit --dns
      # (STRIX_DOCKER_SANDBOX_DNS, pinned into the container by the sitecustomize
      # patch; the strix-vpn :53 DNAT then tunnels it). Prove that end-to-end:
      # the sandbox's resolver egress must differ from THIS host's real one.
      # Self-calibrating (no hardcoded IP); edns.ip-api.com echoes the resolver
      # that looked it up, and its per-request subdomain defeats DNS caching.
      local sbdns host_dns vpn_dns
      sbdns=10.64.0.1
      # edns.ip-api.com returns pretty-printed JSON ("ip": "x"), so strip
      # whitespace before matching or the grep finds nothing (=> false "<none>").
      host_dns=$(curl -sL --max-time 10 https://edns.ip-api.com/json 2>/dev/null \
                   | tr -d ' \n' | grep -o '"ip":"[^"]*"' | head -1 | cut -d'"' -f4)
      vpn_dns=$(docker run --rm --network strix-vpn --dns "$sbdns" curlimages/curl:8.11.1 \
                  -sL --max-time 20 https://edns.ip-api.com/json 2>/dev/null \
                  | tr -d ' \n' | grep -o '"ip":"[^"]*"' | head -1 | cut -d'"' -f4)
      if [ -z "$vpn_dns" ] || [ "$vpn_dns" = "$host_dns" ]; then
        echo "strixvpn: ABORT — DNS leak or no tunnel DNS (sandbox=''${vpn_dns:-<none>} host=''${host_dns:-<none>}); refusing to launch." >&2
        return 1
      fi
      echo "strixvpn: DNS via tunnel -> $vpn_dns (host resolver $host_dns)"
      ( export STRIX_DOCKER_SANDBOX_NETWORK=strix-vpn STRIX_DOCKER_SANDBOX_DNS="$sbdns"; strix "$@" )
    }
  '';

  # Caido readiness patch, auto-imported via PYTHONPATH from the strix()
  # wrapper above. Its own (otherwise empty) dir is the PYTHONPATH entry so
  # Python picks up *only* this sitecustomize.py, nothing else of ours.
  xdg.configFile."strix/pythonpath/sitecustomize.py".source = ./strix-caido-readiness.py;
}
