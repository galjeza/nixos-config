# redteam-vm — a disposable, egress-locked NixOS attack VM.
#
# PURPOSE (adversary-emulation red team opsec, solo operator):
#   - Your real host and identity NEVER touch the target. The VM has its own
#     neutral identity and its ONLY route to the internet is a Mullvad tunnel.
#   - Egress is managed by the Mullvad daemon (option "C"): it owns the tunnel,
#     does automatic dead-relay failover, and runs multihop + DAITA pinned to
#     EUROPE (see mullvad-setup below — an unpinned relay once wandered to
#     Australia, ~560ms; EU-pinned is ~80ms with the same privacy on). Its
#     "lockdown mode" is the host killswitch — and crucially it is FAIL-CLOSED
#     even across a daemon crash/restart: the blocking firewall rules it installs
#     live in the kernel, so a dead daemon means no egress, not a leak.
#   - One thing the daemon's killswitch does NOT reliably cover is Docker's
#     *forwarded* (container) traffic. The Strix sandbox runs in Docker, so we
#     keep ONE small nftables backstop: drop any forwarded packet leaving the raw
#     NIC (eth0). Container traffic can then only exit via the tunnel or not at
#     all — a sandbox leak is structurally blocked regardless of what Mullvad
#     does with the forward hook. (This is the one deliberate retention from the
#     old hand-rolled killswitch; everything else is now the daemon's job.)
#   - NO IPv6 anywhere, so a v4-only leak path can't be bypassed over v6
#     (the classic VPN leak). Mullvad blocks v6 too — belt and suspenders.
#   - Loot/engagement data stays INSIDE the disposable disk (ops.qcow2): there
#     are no writable host shares, so nothing the VM produces touches the host
#     filesystem. Pull findings off over the tunnel/scp; `vm-reset` (delete the
#     overlay) takes all of it with the box.
#   - Secrets (the Mullvad account number, the Strix/OpenCode key) are NOT in
#     this repo. They're read at runtime from a host directory shared read-only
#     into the guest, so you swap identities per operation and the repo carries
#     no attribution.
#
# Before you operate, `opcheck` (a fail-closed preflight) must pass: it refuses
# unless the daemon is up, the tunnel is Connected, and real egress shows a
# Mullvad exit IP. The `strix` wrapper runs it automatically and won't launch if
# it fails. ONE-TIME verification after a rebuild: `systemctl stop mullvad-daemon`
# then `curl https://am.i.mullvad.net` — it must get NOTHING (lockdown holds the
# killswitch closed with the daemon dead). Prove that before you rely on it.
#
# This is the *operating environment*, not a toolkit. It is deliberately
# tool-agnostic: bring your own (quiet) tradecraft.
#
# BUILD / RUN (see the module's companion notes):
#   nixos-rebuild build-vm --flake ~/nixos-config#redteam-vm
#   ./result/bin/run-ops-vm            # headless (no GUI window); SSH in instead
#   ssh -p 2222 operator@localhost     # host:2222 -> guest:22  (pw: operator)
# The `vm` zsh alias does build+boot(background)+ssh in one shot — see zsh.nix.
# RESET to a clean box:  rm -f ops.qcow2   (the writable overlay in your cwd)
#
# HOST-SIDE PREREQUISITES (create once; keep on an encrypted volume):
#   mkdir -p ~/.config/redteam/secrets
#   # drop your Mullvad ACCOUNT NUMBER (one line, digits only) into the secrets dir:
#   #   ~/.config/redteam/secrets/mullvad-account
#   # Strix -> OpenCode, mirrored from the laptop so the agent works out of the box:
#   #   ~/.config/redteam/secrets/strix-cli-config.json  (copy of ~/.strix/cli-config.json)
#   #   ~/.config/redteam/secrets/env   (one line: export OPENCODE_API_KEY=...)
#   # There is no host loot share: findings live in the VM and leave over the tunnel.
# NOTE on device slots: Mullvad registers a new device on each `account login`.
# The setup service only logs in when not already logged in, so reboots within an
# engagement are free; a `vm-reset` wipes daemon state and logs in afresh,
# consuming a slot (max 5). Revoke stale VM devices with `mullvad account
# list-devices` / `revoke-device` (or on the Mullvad account page) now and then.
#
# This config is a VM ONLY — it imports the qemu-vm profile directly so it
# evaluates and builds without a hardware-configuration.nix. It is intentionally
# NOT in the `hosts` list in flake.nix (that recipe drags in the desktop
# common.nix + home-manager); it's wired up as its own nixosConfigurations entry.
{
  config,
  pkgs,
  lib,
  modulesPath,
  ...
}:
let
  # Manual exit-rotation pool: European Mullvad countries (keeps latency sane).
  # `vpn-relay` with no arg picks one at random; with a 2-letter code it pins
  # that country. Dead-relay FAILOVER is automatic (the daemon handles it), so
  # this is only for deliberately changing exit IP (e.g. per-IP rate limits),
  # NOT for staying online. Codes with no relay are simply rejected by Mullvad.
  europeanCodes = [
    "al"
    "at"
    "be"
    "bg"
    "hr"
    "cz"
    "dk"
    "ee"
    "fi"
    "fr"
    "de"
    "gr"
    "hu"
    "ie"
    "it"
    "nl"
    "no"
    "pl"
    "pt"
    "ro"
    "rs"
    "sk"
    "es"
    "se"
    "ch"
    "gb"
    "ua"
  ];

  # Sticky-exit ports. Each is a STABLE single-relay SOCKS exit (one fixed IP, no
  # rotation) on top of the same tunnel — for authenticated/stateful work. The
  # agent/operator uses one; if its IP gets blocked, move to the next port for a
  # fresh stable IP, all without a tunnel reconnect. One glider instance per port
  # (glider's forward set is per-process, so distinct relays need distinct procs).
  stickyPorts = [
    1081
    1082
    1083
  ];

  # `vpn-relay [cc]` — change the Mullvad EXIT country and reconnect.
  vpnRelay = pkgs.writeShellApplication {
    name = "vpn-relay";
    runtimeInputs = [
      config.services.mullvad-vpn.package
      pkgs.coreutils
    ];
    text = ''
      # vpn-relay [country-code] — no arg: a random European exit; arg: that
      # country. Reconnects after. Multihop entry/DAITA are left as configured.
      codes=(${lib.concatMapStringsSep " " (c: "\"${c}\"") europeanCodes})
      cc="''${1:-}"
      [ -n "$cc" ] || cc="''${codes[$((RANDOM % ''${#codes[@]}))]}"
      mullvad relay set location "$cc"
      mullvad reconnect
      echo "exit -> $cc"
    '';
  };

  # opencode + Qwen Code config for the VM: the SAME provider list as the
  # laptop/desktop (../llm-clients.nix), with the two Ollama URLs swapped for in-SLIRP
  # virtual addresses that QEMU proxies from the HOST (the guestfwds in
  # virtualisation.forwardPorts below):
  #   10.0.2.100:11434 -> the desktop's Ollama, over the host's Tailscale
  #   10.0.2.101:11434 -> the laptop's own Ollama (host loopback)
  # So model requests leave via the LAPTOP, never the VM's Mullvad tunnel, and
  # inside the VM the destination is only a private 10.x addr (allowed by
  # Mullvad `lan set allow`; the fail-closed killswitch is untouched). This is
  # local infra you own — the target never sees it — so it's opsec-neutral, and
  # prompts stay on your machines. The built-in providers (opencode-go,
  # zai-coding-plan) stay available alongside.
  # Qwen Code (`llmClients.qwen-code`) gets the same two Ollamas the same way.
  llmClients = import ../llm-clients.nix {
    inherit pkgs;
    localURL = "http://10.0.2.101:11434";
    desktopURL = "http://10.0.2.100:11434";
  };
  opencodeConfig = pkgs.writeText "opencode.json" (builtins.toJSON llmClients.opencodeConfig);

  # opencode reuses a single shared background server (`serve --service`). If one
  # gets spawned before the secrets env is in its environment (a boot-time race —
  # it has happened), it has NO provider keys, and every later `opencode` that
  # reuses it sees only the free `opencode/*` + ollama models: no `opencode-go`,
  # no z.ai GLM. Wrap opencode so each launch drops any *keyless* shared server
  # first; this key-loaded invocation then spawns a fresh keyed one. Only servers
  # missing OPENCODE_API_KEY are killed, so a healthy keyed one is never touched.
  opencodeOps = pkgs.symlinkJoin {
    name = "opencode-ops-${pkgs.opencode.version}";
    paths = [ pkgs.opencode ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/opencode --run '
        for __p in $(${pkgs.procps}/bin/pgrep -f "[.]opencode-wrapped.* serve" 2>/dev/null); do
          ${pkgs.gnugrep}/bin/grep -q "^OPENCODE_API_KEY=" "/proc/$__p/environ" 2>/dev/null \
            || kill "$__p" 2>/dev/null
        done
        unset __p
      '
    '';
    inherit (pkgs.opencode) meta;
  };

  # ── Strix LLM backend: a pool of DeepSeek-V4.1-Flash accounts ───────────────
  # Strix uses ONE model only — DeepSeek-V4.1-Flash — pooled across however many
  # subscriptions you own, on TWO providers that both serve it over a plain
  # OpenAI chat/completions endpoint:
  #   • OpenCode Go  (OPENCODE_API_KEY_*)    base https://opencode.ai/inference/go/openai/v1
  #   • CommandCode  (COMMANDCODE_API_KEY_*) base https://api.commandcode.ai/provider/v1
  # Per-account caps are the throttle, so the way to scale is more accounts, not a
  # bigger model list. A local LiteLLM proxy (the standard tool for juggling
  # multiple API keys) fronts them all under one `deepseek` group: it round-robins
  # requests across every key and, when one is spent, retries the request onto the
  # others — all mid-scan, no restart. Strix just points at the proxy; it never sees
  # the individual keys. NB the "spent" signal is HTTP *402* ("limit is used up"),
  # not 429 — see the retry_policy note below for why that distinction is load-
  # bearing (a 402 is a BadRequestError, which LiteLLM will not retry unless told).
  #
  # Both providers are generic `openai/` deployments (Bearer auth + a per-account
  # session header: x-opencode-session for OpenCode, CommandCode-Session-Id for
  # CommandCode), so there is no dependency on any LiteLLM provider plugin. Their
  # upstream model ids differ (deepseek-v4.1-flash vs deepseek/deepseek-v4.1-flash).
  # Loopback only (127.0.0.1), so no killswitch/firewall change; the upstream calls
  # still egress through Mullvad like all VM traffic.
  strixPoolPort = 4000;
  # LiteLLM 1.108.0 REFUSES TO START without a master key, and rejects a *weak* one
  # (short/guessable → it falls through to the virtual-key DB path and 401s every
  # request with `token_not_found_in_db`). So this must be a strong token, passed via
  # the authoritative LITELLM_MASTER_KEY env var (not general_settings.master_key).
  # It is NOT a real secret — the proxy binds 127.0.0.1 only in a disposable
  # single-user VM and guards nothing external (provider keys live in secrets/env) —
  # so a fixed literal in the repo is fine; it just has to match on both ends.
  strixPoolKey = "sk-strixpool-f6ec8dae33c15529cb1085e5cd5d486a19cc39c7ef735997d53182c5f9936961";

  # Default Strix instruction: the task + guardrails the agent runs under. The
  # strix() wrapper injects it as --instruction-file /etc/strix/instruction.md
  # (default ON; STRIX_FOCUS=0, or your own --instruction/--instruction-file for a
  # run, skips it). A FILE (written from this string via environment.etc below),
  # not an inline --instruction arg, so the text can carry markdown, backticks and
  # newlines with no shell-metacharacter escaping.
  strixInstruction = ''
    # Objective: take over the shop, not grade it

    These targets are online stores. The engagement succeeds when we can demonstrate any one of the following, and that is where the budget belongs:

    - Admin/backoffice access to the store (WP-Admin, OpenCart/PrestaShop/Shopify backoffice): auth bypass, exposed or default credentials, forged sessions, unauthenticated admin actions.
    - Code execution or file write on the web server.
    - Database read: SQL injection, exposed database, APIs that return raw data.
    - Control over what visitors see: editing pages, products or templates, plugin installs, cache poisoning.
    - Infrastructure and control plane: hosting panel, phpMyAdmin, webmail, staging/dev, git/CI, internal APIs, exposed service ports, payment/crypto portals (e.g. BTCPay).
    - Secrets: payment-gateway keys and admin consoles, SMTP, cloud/DB credentials — from JS bundles, error logs, .git, source backups, env files, installers, mobile apps, API docs.

    Anything that does not lead to one of these is out of scope. Do not spend turns, sub-agents or PoCs on:

    - Pricing, cart and checkout logic: negative quantity, price/fee/shipping/currency tampering, coupons, marking an order paid, duplicate-order races, stock. Never place a real order to prove one.
    - Customer-to-customer access: another customer's orders, address, wishlist, cart, tickets or PII. Same for customer account hygiene: enumeration, rate limits, lockout, CAPTCHA, session handling, OTP and reset-token quirks. Pick these up only if the same flaw reaches a staff/admin account or changes site content.
    - XSS, CSRF, open redirect, headers and TLS, except as a working step toward an admin session.
    - Version or CVE exposure without a demonstrated path to admin or RCE; treat it as a lead.

    Budget rules:
    - If a lead turns out to be customer-level or price-level, leave a one-line note and move on. No validator, follow-up or deep-dive agents for it.
    - Close out-of-scope classes in the coverage ledger with one not-applicable line; no coverage-closure or residual sweeps for them.
    - Time-box WAF and challenge workarounds. If the storefront stays unreachable, move to the origin, other hosts, apps and archives rather than grinding the challenge.
    - Once access is proven, spend what is left turning it into the goals above (admin, DB, secrets, adjacent hosts) instead of returning to checklist coverage.

    # Stop the moment the shop is taken — hand back to the operator

    This overrides the budget rule above: the goal is ONE proven takeover, then the operator drives. The instant any agent (you or a sub-agent) has a PROVEN success objective from the top of this file — admin/backoffice access, code execution or file write, database read, control of what visitors see, control-plane/infrastructure access, or secrets that directly grant one of these — treat the engagement as won and STOP rather than continuing or hunting for more:

    - Do not spawn any new sub-agents, and tell every running sub-agent to stop. Do not start new scans, expand coverage, or chase further findings.
    - Record the proven finding clearly: exactly what it is, the steps to reproduce it, and what access it grants.
    - Then call `wait_for_user` to hand control to the operator and wait for instructions. Do NOT call `finish_scan` or otherwise end the run — the operator will guide the next steps (deeper exploitation, pivoting to the other goals) manually from here.

    One proven takeover is the stop signal, even if other agents are mid-task.
  '';

  litellmProxyEnv = pkgs.python3.withPackages (
    ps: [ ps.litellm ] ++ ps.litellm.optional-dependencies.proxy
  );
  # LiteLLM pre-call hook that neutralises DeepSeek's "empty content" 400.
  # DeepSeek-V4.1-Flash is a reasoning model: an assistant turn truncated at
  # max_tokens while still *reasoning* comes back as content:"" + reasoning_content,
  # and the client stores + replays that empty-content message (most visibly during
  # context compaction, which re-sends the whole history). DeepSeek rejects an
  # empty-STRING content with `invalid_request_error, param: messages[N].content`
  # — and BOTH resellers forward to the same DeepSeek, so every pooled account
  # rejects it identically and the agent is wedged (its history replays the bad
  # message every turn). DeepSeek accepts " " or null, so rewrite blanks: null when
  # the turn carries tool_calls (valid), else a single space. Registered via
  # litellm_settings.callbacks and put on PYTHONPATH by the service below.
  strixSanitizer = pkgs.writeTextDir "strix_sanitize.py" ''
    from litellm.integrations.custom_logger import CustomLogger

    def _fix(messages):
        if not isinstance(messages, list):
            return
        for m in messages:
            if not isinstance(m, dict):
                continue
            c = m.get("content", None)
            has_tc = bool(m.get("tool_calls"))
            if c is None:
                continue  # already valid (e.g. assistant + tool_calls)
            if isinstance(c, str):
                if c.strip() == "":
                    m["content"] = None if has_tc else " "
            elif isinstance(c, list):
                text_ok = any(
                    isinstance(p, dict) and str(p.get("text", "")).strip()
                    for p in c
                )
                if len(c) == 0 or not text_ok:
                    m["content"] = None if has_tc else " "

    class ContentSanitizer(CustomLogger):
        async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):
            try:
                _fix(data.get("messages"))
            except Exception:
                pass
            return data

    handler = ContentSanitizer()
  '';
  # Launcher: build the router config from whatever OPENCODE_API_KEY_* and
  # COMMANDCODE_API_KEY_* are in the secrets env (one pooled deployment each — keys
  # referenced as os.environ/… so they never land in the config file), then run the
  # proxy. Add an account by adding one `export OPENCODE_API_KEY_C=…` (or
  # `export COMMANDCODE_API_KEY_A=…`) line to the host's
  # ~/.config/redteam/secrets/env and restarting strix-llm-pool.
  strixLlmPool = pkgs.writeShellApplication {
    name = "strix-llm-pool";
    runtimeInputs = [
      pkgs.coreutils
      litellmProxyEnv
    ];
    text = ''
      if [ -r /run/ops-secrets/env ]; then
        # shellcheck disable=SC1091
        . /run/ops-secrets/env
      fi
      cfg="$(mktemp --tmpdir strix-pool.XXXXXX.yaml)"
      trap 'rm -f "$cfg"' EXIT
      # Emit one pooled deployment. Args: $1=env-var-name holding the key,
      # $2=api_base, $3=model-id sent upstream, $4=per-deployment session-header
      # name. The key is referenced as os.environ/<name> so it never lands in the
      # file; a fresh UUID session id is minted per deployment.
      emit_deploy() {
        local sess
        sess="$(cat /proc/sys/kernel/random/uuid)"
        printf '  - model_name: deepseek\n'
        printf '    litellm_params:\n'
        printf '      model: openai/%s\n' "$3"
        printf '      api_base: %s\n' "$2"
        printf '      api_key: os.environ/%s\n' "$1"
        printf '      extra_headers:\n'
        printf '        %s: "%s"\n' "$4" "$sess"
        printf '        User-Agent: strix-agent\n'
      }
      n=0
      {
        echo 'model_list:'
        # Enumerate keys with bash prefix-expansion (''${!PREFIX@}) — sorted, and
        # it excludes the bare OPENCODE_API_KEY (different prefix). NB: this nixpkgs
        # bash has no `compgen` builtin, so do not reach for it here.
        # OpenCode-Go accounts (OPENCODE_API_KEY_*): opencode.ai Go endpoint,
        # model id deepseek-v4.1-flash, x-opencode-session header.
        for v in "''${!OPENCODE_API_KEY_@}"; do
          [ -n "''${!v:-}" ] || continue
          emit_deploy "$v" 'https://opencode.ai/inference/go/openai/v1' 'deepseek-v4.1-flash' 'x-opencode-session'
          n=$((n + 1))
        done
        # CommandCode accounts (COMMANDCODE_API_KEY_*): api.commandcode.ai Provider
        # API, model id deepseek/deepseek-v4.1-flash, CommandCode-Session-Id header.
        for v in "''${!COMMANDCODE_API_KEY_@}"; do
          [ -n "''${!v:-}" ] || continue
          emit_deploy "$v" 'https://api.commandcode.ai/provider/v1' 'deepseek/deepseek-v4.1-flash' 'CommandCode-Session-Id'
          n=$((n + 1))
        done
        printf 'router_settings:\n'
        printf '  routing_strategy: simple-shuffle\n'
        printf '  num_retries: 3\n'
        printf '  allowed_fails: 1\n'
        printf '  cooldown_time: 300\n'
        # retry_policy.BadRequestErrorRetries is LOAD-BEARING for provider failover.
        # The providers do NOT signal an exhausted account with 429 (which LiteLLM
        # would retry by default) — OpenCode Go returns HTTP *402* ("limit is used
        # up"), which LiteLLM maps to litellm.BadRequestError, and a BadRequestError
        # is NOT retried by default. With no retry, the router never re-runs
        # deployment selection, so a request that lands on an exhausted account dies
        # on the spot ("No fallback was attempted") instead of shuffling to a healthy
        # one (e.g. the CommandCode key when both OpenCode keys are spent). Giving
        # BadRequestError a retry budget flips that on: each retry re-selects and
        # SKIPS the deployment that just failed, so it walks onto a sibling. The
        # budget is $n (the pool size) so it can step past every exhausted account —
        # with k accounts, up to k-1 may be 402-spent at once — and land on the last
        # healthy one. A policy count takes precedence over num_retries for its error
        # kind; kinds not listed here still use num_retries (so 5xx/timeout are
        # unaffected), and RateLimitErrorRetries keeps the original 429 behaviour.
        printf '  retry_policy:\n'
        printf '    BadRequestErrorRetries: %d\n' "$n"
        printf '    RateLimitErrorRetries: 3\n'
        printf 'litellm_settings:\n'
        printf '  drop_params: true\n'
        printf '  telemetry: false\n'
        # Pre-call hook that rewrites empty-string message content so DeepSeek's
        # reasoning-truncated assistant turns don't 400 the whole request
        # (strixSanitizer; its dir is on PYTHONPATH via the service environment).
        printf '  callbacks: ["strix_sanitize.handler"]\n'
        # No general_settings.master_key: the proxy binds 127.0.0.1 only, inside a
        # single-user disposable VM, and Docker sandbox containers reach the VM
        # host via the bridge gateway, never its loopback — so proxy auth buys
        # nothing here. Setting master_key put LiteLLM 1.108.0 on the virtual-key
        # DB-lookup path and it rejected the key (token_not_found_in_db / 401), so
        # it is deliberately omitted → open on loopback, any client key accepted.
      } >"$cfg"
      if [ "$n" -eq 0 ]; then
        echo "strix-llm-pool: no OPENCODE_API_KEY_*/COMMANDCODE_API_KEY_* in /run/ops-secrets/env — nothing to pool." >&2
        exit 1
      fi
      echo "strix-llm-pool: pooling $n DeepSeek-V4.1-Flash account(s) on 127.0.0.1:${toString strixPoolPort}" >&2
      exec litellm --config "$cfg" --host 127.0.0.1 --port ${toString strixPoolPort} --num_workers 1
    '';
  };

  # `llm-usage` — show per-account usage/limits for every pooled subscription.
  # OpenCode Go exposes GET https://opencode.ai/zen/go/v1/usage (Bearer key) →
  # rolling(5h)/weekly/monthly percent + status + reset times; we print and flag
  # any capped window. CommandCode has NO usage route on its provider API (all
  # 404) — usage is Studio-UI-only — so we just confirm each key is live via
  # /models and point at the dashboard. Reads the same keys the pool does, from
  # the secrets share; queries egress through Mullvad like all VM traffic.
  llmUsage = pkgs.writeShellApplication {
    name = "llm-usage";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      if [ -r /run/ops-secrets/env ]; then
        # shellcheck disable=SC1091
        . /run/ops-secrets/env
      fi
      now="$(date -u '+%Y-%m-%d %H:%M UTC')"
      printf '\n  LLM pool usage — DeepSeek-V4.1-Flash   (%s)\n\n' "$now"

      printf '  OpenCode Go\n'
      oc_any=0
      for v in "''${!OPENCODE_API_KEY_@}"; do
        [ -n "''${!v:-}" ] || continue
        oc_any=1
        label="''${v##*_}"
        tmp="$(mktemp)"
        code="$(curl -sS -o "$tmp" -w '%{http_code}' --max-time 20 \
          https://opencode.ai/zen/go/v1/usage -H "Authorization: Bearer ''${!v}" 2>/dev/null || echo 000)"
        if [ "$code" = 200 ]; then
          jq -r --arg l "$label" '
            .usage as $u |
            [{n:"5h",w:$u.rolling},{n:"week",w:$u.weekly},{n:"month",w:$u.monthly}] as $ws |
            ($ws | map(select(.w.status=="rate-limited" or ((.w.percent // 0) >= 100)))) as $cap |
            "    \($l)   5h \($u.rolling.percent)%   week \($u.weekly.percent)%   month \($u.monthly.percent)%   " +
            (if ($cap|length) > 0
             then "CAPPED: \($cap|map(.n)|join(",")) (soonest reset \($cap|map(.w.resetsAt)|min|.[5:16]|sub("T";" ")) UTC)"
             else "ok (month resets \($u.monthly.resetsAt[5:16]|sub("T";" ")) UTC)" end)
          ' "$tmp" 2>/dev/null || printf '    %s   ? parse error\n' "$label"
        elif [ "$code" = 401 ] || [ "$code" = 403 ]; then
          printf '    %s   key rejected (HTTP %s)\n' "$label" "$code"
        else
          printf '    %s   error (HTTP %s)\n' "$label" "$code"
        fi
        rm -f "$tmp"
      done
      [ "$oc_any" = 1 ] || printf '    (none configured)\n'

      printf '\n  CommandCode   (usage not exposed via API — see Studio: https://commandcode.ai)\n'
      cc_any=0
      for v in "''${!COMMANDCODE_API_KEY_@}"; do
        [ -n "''${!v:-}" ] || continue
        cc_any=1
        label="''${v##*_}"
        code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 \
          https://api.commandcode.ai/provider/v1/models -H "Authorization: Bearer ''${!v}" 2>/dev/null || echo 000)"
        if [ "$code" = 200 ]; then
          printf '    %s   key live\n' "$label"
        else
          printf '    %s   key check failed (HTTP %s)\n' "$label" "$code"
        fi
      done
      [ "$cc_any" = 1 ] || printf '    (none configured)\n'
      printf '\n'
    '';
  };

  # `opcheck` — fail-closed preflight. Refuses to say OK unless the VM is
  # provably locked to the tunnel RIGHT NOW. The strix() wrapper gates on it.
  preflight = pkgs.writeShellApplication {
    name = "opcheck";
    runtimeInputs = [
      config.services.mullvad-vpn.package
      pkgs.curl
      pkgs.jq
      pkgs.systemd
      pkgs.iproute2
    ];
    # NB: writeShellApplication runs with `set -euo pipefail`, so avoid piping a
    # long-running producer into an early-exiting consumer (head/grep -q) — the
    # producer gets SIGPIPE and pipefail makes opcheck exit 141 spuriously, which
    # would wrongly block the strix() gate. Use captured output + case/jq instead.
    text = ''
      fail() { echo "opcheck: NOT SAFE — $1" >&2; exit 1; }

      # --- The structural gate (this is what actually proves safety) ---
      # If lockdown is armed AND the only route to the internet is the Mullvad
      # tunnel AND egress actually works, then any packet that reaches the
      # internet HAS gone through Mullvad — lockdown drops everything else. These
      # four checks alone prove it, with zero dependency on any single external
      # probe. am.i.mullvad.net used to BE the gate, and a relay that couldn't
      # reach that one host false-blocked the whole VM; now it's only a bonus
      # confirmation (below) and can never block on its own flakiness.
      systemctl is-active --quiet mullvad-daemon || fail "mullvad-daemon not running"

      status_out=$(mullvad status 2>/dev/null || true)
      state=''${status_out%%$'\n'*}
      case "$state" in
        Connected*) : ;;
        *) fail "tunnel not Connected ($state)" ;;
      esac

      # Killswitch armed? "Block traffic when the VPN is disconnected: on"
      lockdown_out=$(mullvad lockdown-mode get 2>/dev/null || true)
      case "$lockdown_out" in
        *": on") : ;;
        *) fail "lockdown-mode is OFF — killswitch not armed ($lockdown_out)" ;;
      esac

      # Default route to the internet must go out the Mullvad wg tunnel.
      route_out=$(ip route get 1.1.1.1 2>/dev/null || true)
      case "$route_out" in
        *" dev wg"*) : ;;
        *) fail "route to the internet is NOT via the Mullvad tunnel ($route_out)" ;;
      esac
      iface=''${route_out#*dev }
      iface=''${iface%% *}

      # Egress must actually work. If the tunnel were down, lockdown blocks this
      # and curl returns nothing — that's the fail-closed path. Any HTTP status
      # proves live egress, which (given the checks above) exits via Mullvad.
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 https://1.1.1.1 2>/dev/null || true)
      case "$code" in
        [0-9][0-9][0-9]) : ;;
        *) fail "no working egress (curl got '$code' — tunnel down? fail-closed)" ;;
      esac

      # --- Bonus confirmation (never blocks on its own unreachability) ---
      # am.i.mullvad.net names the exit and confirms it's a Mullvad server. If it
      # ANSWERS and says we are NOT a Mullvad exit, that's a real leak -> HARD
      # FAIL. If it just can't be reached from this relay, we do NOT fail — the
      # structural gate above already guarantees Mullvad. (printf|jq is a tiny,
      # fully-buffered producer, so no SIGPIPE under pipefail; never pipe a
      # long-running producer into an early-exiting consumer like head/grep -q.)
      j=$(curl -s --max-time 10 https://am.i.mullvad.net/json 2>/dev/null || true)
      if [ -n "$j" ] && printf '%s' "$j" | jq -e . >/dev/null 2>&1; then
        if printf '%s' "$j" | jq -e '.mullvad_exit_ip == true' >/dev/null 2>&1; then
          host=$(printf '%s' "$j" | jq -r '.mullvad_exit_ip_hostname // "?"')
          country=$(printf '%s' "$j" | jq -r '.country // "?"')
          echo "opcheck OK -> $host ($country) [confirmed by am.i.mullvad.net]"
        else
          leaked=$(printf '%s' "$j" | jq -r '.ip // "?"')
          fail "LEAK — am.i.mullvad.net says this is NOT a Mullvad exit ($leaked)"
        fi
      else
        echo "opcheck OK -> egress via $iface, lockdown armed [am.i.mullvad.net unreachable from this relay; structural gate passed]"
      fi
    '';
  };

  # ── Rotating-exit SOCKS proxy (no-reconnect IP rotation) ────────────────────
  # One stable tunnel, but each CONNECTION can egress a different Mullvad relay by
  # going through that relay's built-in SOCKS5 proxy (10.124.x.x:1080, resolvable
  # inside the tunnel as <relay>-socks5-NNN.relays.mullvad.net). glider load-
  # balances new connections round-robin across the whole EU relay pool, so the
  # exit IP rotates with NO reconnect/pause — the tunnel, routes and killswitch
  # never move (data-plane only). Native multihop stays ON: non-rotated traffic
  # keeps its 2-hop privacy; rotated traffic takes a 3rd hop (tunnel exit ->
  # SOCKS relay). This is a 2nd hop ON TOP of the tunnel, so if the tunnel is down
  # the SOCKS upstreams (10.124.x.x, in-tunnel only) are unreachable -> fail-closed,
  # same guarantee as everything else.

  # `eu-relay-socks` — print every EU Mullvad WireGuard relay's SOCKS5 hostname,
  # one per line. Shared by the pool (rotating) and sticky generators. Uses
  # `mullvad relay list` (the daemon's local cache — no extra egress), keeps EU
  # relays only (the europeanCodes list), and derives the SOCKS5 name from the
  # WireGuard name (at-vie-wg-001 -> at-vie-wg-socks5-001.relays.mullvad.net).
  euRelaySocks = pkgs.writeShellApplication {
    name = "eu-relay-socks";
    runtimeInputs = [
      config.services.mullvad-vpn.package
      pkgs.gawk
    ];
    text = ''
      mullvad relay list | gawk -v codes="${lib.concatStringsSep " " europeanCodes}" '
        BEGIN { n = split(codes, a, " "); for (i = 1; i <= n; i++) eu[a[i]] = 1 }
        # Country header: no leading space, ends with "(cc)". Capture cc.
        /^[A-Za-z].*\([a-z][a-z]\)[[:space:]]*$/ {
          cc = $0; sub(/.*\(/, "", cc); sub(/\).*/, "", cc); cur = cc; next
        }
        # WireGuard relay line: "<cc>-<city>-wg-NNN (<ips>) - hosted by ...". (The
        # protocol label "WireGuard" is no longer printed now that every relay is
        # WireGuard; the -wg-NNN hostname is the reliable marker — bridges are -br-.)
        /-wg-[0-9]+ \(/ {
          if (cur in eu) {
            host = $1
            sub(/-[0-9]+$/, "-socks5&", host)   # at-vie-wg-001 -> at-vie-wg-socks5-001
            print host ".relays.mullvad.net"
          }
        }
      '
    '';
  };

  # `vpn-pool-gen` — regenerate glider's ROUND-ROBIN forwarder list over the whole
  # EU relay set. Writes /run/vpn-pool/glider.conf (listen :1080). Run by the
  # rotator service's ExecStartPre; `vpn-pool-refresh` restarts to re-pull.
  vpnPoolGen = pkgs.writeShellApplication {
    name = "vpn-pool-gen";
    runtimeInputs = [
      euRelaySocks
      pkgs.gnused
      pkgs.coreutils
    ];
    text = ''
      mkdir -p /run/vpn-pool
      conf=/run/vpn-pool/glider.conf
      tmp=$(mktemp)
      {
        # Listen on :1080 (all interfaces). eth0:1080 is dropped by the inbound
        # firewall (not in allowedTCPPorts); docker0:1080 is opened so the Strix
        # sandbox reaches it at host.docker.internal:1080; 127.0.0.1 serves the
        # host `rot`/`rotsh`. check=disable: no background health probing (no
        # constant traffic fanned across every relay — the pool is fresh each
        # start; a dead relay just fails one connection).
        echo "listen=socks5://:1080"
        echo "strategy=rr"
        echo "check=disable"
        eu-relay-socks | sed 's#^#forward=socks5://#; s#$#:1080#'
      } > "$tmp"
      # Sanity: must have at least one forwarder, else keep any existing conf.
      if ! grep -q '^forward=' "$tmp"; then
        rm -f "$tmp"
        echo "vpn-pool-gen: no EU relays found (tunnel down, or relay-list format changed) — keeping previous pool" >&2
        [ -s "$conf" ] && exit 0
        exit 1
      fi
      mv "$tmp" "$conf"
      echo "vpn-pool-gen: $(grep -c '^forward=' "$conf") EU exit relays in the pool"
    '';
  };

  # `vpn-sticky-gen` — pin each sticky port to one DISTINCT EU relay (a stable exit
  # IP, no rotation). Writes /run/vpn-pool/sticky-<port>.conf. Run by the
  # vpn-sticky-gen service; `sticky-swap` restarts it to re-roll to fresh relays.
  vpnStickyGen = pkgs.writeShellApplication {
    name = "vpn-sticky-gen";
    runtimeInputs = [
      euRelaySocks
      pkgs.coreutils
    ];
    text = ''
      mkdir -p /run/vpn-pool
      ports="${lib.concatMapStringsSep " " toString stickyPorts}"
      mapfile -t pool < <(eu-relay-socks | shuf)
      if [ "''${#pool[@]}" -eq 0 ]; then
        echo "vpn-sticky-gen: no EU relays found (tunnel down?) — keeping previous sticky confs" >&2
        exit 0
      fi
      i=0
      for p in $ports; do
        # First N picks are distinct (pool size >> number of sticky ports); the
        # modulo is just a safety wrap if the pool is ever smaller than N.
        r="''${pool[$((i % ''${#pool[@]}))]}"
        i=$((i + 1))
        {
          echo "listen=socks5://:$p"
          echo "check=disable"
          echo "forward=socks5://$r:1080"
        } > "/run/vpn-pool/sticky-$p.conf"
      done
      echo "vpn-sticky-gen: sticky ports [$ports] pinned to distinct EU relays"
    '';
  };

  # `poolcheck` — prove the rotator egresses via Mullvad AND actually rotates.
  # Fail-closed: a non-Mullvad answer (or none) through the proxy is a hard fail.
  poolcheck = pkgs.writeShellApplication {
    name = "poolcheck";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
      pkgs.systemd
    ];
    text = ''
      fail() { echo "poolcheck: NOT OK — $1" >&2; exit 1; }
      systemctl is-active --quiet vpn-rotator || fail "vpn-rotator service not running"
      probe() { curl -s --max-time 20 --socks5-hostname 127.0.0.1:1080 https://am.i.mullvad.net/json 2>/dev/null || true; }

      j1=$(probe)
      [ -n "$j1" ] || fail "no answer through the rotator (tunnel down? empty pool? fail-closed)"
      printf '%s' "$j1" | jq -e '.mullvad_exit_ip == true' >/dev/null 2>&1 \
        || fail "LEAK/mismatch — the proxy exit is NOT a Mullvad IP ($(printf '%s' "$j1" | jq -r '.ip // "?"'))"
      ip1=$(printf '%s' "$j1" | jq -r '.ip // "?"')
      h1=$(printf '%s' "$j1" | jq -r '.mullvad_exit_ip_hostname // "?"')

      # A second probe is a new TCP connection -> next relay in round-robin.
      j2=$(probe)
      ip2=$(printf '%s' "$j2" | jq -r '.ip // "?"')
      h2=$(printf '%s' "$j2" | jq -r '.mullvad_exit_ip_hostname // "?"')

      echo "poolcheck OK — exit1 $ip1 ($h1) | exit2 $ip2 ($h2)"
      if [ "$ip1" != "$ip2" ]; then
        echo "rotation CONFIRMED — exit IP changed between connections"
      else
        echo "note: same exit twice — pool may be tiny, or rr landed the same relay; run again to confirm"
      fi
    '';
  };

  # `vpn-pool-refresh` — re-pull the relay list and restart the rotator.
  vpnPoolRefresh = pkgs.writeShellApplication {
    name = "vpn-pool-refresh";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      sudo systemctl restart vpn-rotator && echo "vpn pool refreshed (rotator restarted)"
    '';
  };

  # `sticky-swap` — re-roll ALL sticky ports to fresh distinct relays (new stable
  # IPs). Restarts the generator then each sticky instance. Use it when a sticky
  # exit IP has been blocked; no tunnel reconnect, so nothing else is disrupted.
  stickySwap = pkgs.writeShellApplication {
    name = "sticky-swap";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      units="vpn-sticky-gen ${lib.concatMapStringsSep " " (p: "vpn-sticky-${toString p}") stickyPorts}"
      # shellcheck disable=SC2086
      sudo systemctl restart $units && echo "sticky exits re-rolled: ${
        lib.concatMapStringsSep ", " (p: ":${toString p}") stickyPorts
      }"
    '';
  };

  # ── Clipboard shared with the host ──────────────────────────────────────────
  # A QEMU guestfwd, like the Ollama ones below, but set by the host's `vm`
  # alias (QEMU_NET_OPTS, 'modules/home/zsh.nix'): every connection to
  # 10.0.2.102:7777 runs the host's `vm-clip-host` with the socket as its
  # stdin/stdout, which hands the first line ("copy"/"paste") to wl-copy or
  # wl-paste. So it works from any shell, zellij or nvim in here, whatever ssh
  # session it was started from. The address is private, so the killswitch's
  # `lan set allow` lets it through (as for Ollama), and the forward chain keeps
  # Docker/Strix containers off it.
  #
  # Not done over the `ssh -Y` X11 forward: sway starts XWayland lazily and only
  # syncs its clipboard with Wayland's while an X window has focus, and a
  # windowless xclip in here never has it — it was tried, neither direction
  # synced.
  #
  # Exposure: any process in the VM (not its containers) can read and set the
  # host clipboard while the VM runs. Copy nothing secret on the host while
  # something untrusted runs in here.
  clipAddr = "10.0.2.102"; # must match vmClipNetOpts in modules/home/zsh.nix
  clipPort = 7777;
  clipcopy = pkgs.writeShellApplication {
    name = "clipcopy";
    runtimeInputs = [ pkgs.socat ];
    text = "{ echo copy; cat; } | socat -u - TCP:${clipAddr}:${toString clipPort}";
  };
  clippaste = pkgs.writeShellApplication {
    name = "clippaste";
    runtimeInputs = [ pkgs.socat ];
    # -t: how long to wait for the reply once our side has sent "paste".
    text = "echo paste | socat -t 10 - TCP:${clipAddr}:${toString clipPort}";
  };

  # One glider instance per sticky port: a single-relay (stable-IP) SOCKS server
  # reading /run/vpn-pool/sticky-<port>.conf (written by vpn-sticky-gen).
  mkStickyService = port: {
    description = "Sticky single-relay SOCKS exit on :${toString port} (stable IP)";
    after = [ "vpn-sticky-gen.service" ];
    requires = [ "vpn-sticky-gen.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = "${pkgs.glider}/bin/glider -config /run/vpn-pool/sticky-${toString port}.conf";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };
in
{
  imports = [ "${modulesPath}/virtualisation/qemu-vm.nix" ];

  # ── Identity scrub ──────────────────────────────────────────────────────────
  # Neutral hostname: it leaks on the wire (DHCP option 12, SMB, mDNS...). On a
  # real engagement set this to something that BLENDS with the target estate
  # (e.g. a Windows-style "DESKTOP-7F3K2P"); "ops" is just a safe placeholder.
  networking.hostName = "ops";
  networking.domain = "";
  time.timeZone = "UTC"; # don't leak your real locale/offset
  i18n.defaultLocale = "en_US.UTF-8";

  # Your host terminal is `foot`, so your interactive shell exports TERM=foot and
  # ssh forwards that value into the guest. This lean image ships no `foot`
  # terminfo entry, so ncurses apps (zellij, strix, nvim) can't resolve the
  # terminal's capabilities and fall back to a monochrome profile — the symptom
  # being strix's subagent status rendering all-white instead of green/red. Ship
  # the full terminfo DB so the guest recognises foot (and kitty/alacritty/etc.).
  environment.enableAllTerminfo = true;

  # foot's terminfo advertises 256 colors, which covers strix/zellij/nvim. But
  # 24-bit truecolor is signalled by $COLORTERM, and ssh does NOT forward it — so
  # it's lost at the guest boundary and truecolor themes quantize to 256. This
  # box is only ever reached over ssh from foot (which IS truecolor), so declaring
  # it here is accurate and gives full 24-bit without depending on ssh env passing.
  environment.variables.COLORTERM = "truecolor";

  # A throwaway operator account (no personal keys, no personal git identity).
  users.mutableUsers = false;
  users.users.operator = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "docker"
    ];
    initialPassword = "operator"; # disposable VM; change if you expose SSH
  };
  security.sudo.wheelNeedsPassword = false;

  # Autologin on the QEMU console so the box is usable immediately.
  services.getty.autologinUser = "operator";

  # ── Disposability ───────────────────────────────────────────────────────────
  # The root overlay (ops.qcow2 in your cwd) is the disposable unit: delete it to
  # reset the whole box. /home persists on that overlay so a `uv tool install
  # strix-agent` and your editor state survive reboots *within* an engagement;
  # loot lives on this overlay too (no host share any more), so deleting the
  # overlay takes everything with it. /tmp stays in RAM.
  boot.tmp.useTmpfs = true;

  # ── Shared host dir (secrets in only) ───────────────────────────────────────
  # 9p share: the Mullvad account number + Strix key stay on the HOST (never in
  # the Nix store or the image), read-only into the guest. There are deliberately
  # NO writable shares out: nothing the VM produces is written to the host, so
  # loot/tooling/editor state live only inside the disposable ops.qcow2 overlay
  # and are gone the instant it is deleted (`vm-reset`). Get findings off the box
  # over the tunnel or scp; do NOT re-add a host share without meaning to.
  virtualisation.sharedDirectories = {
    secrets = {
      source = "/home/galjeza/.config/redteam/secrets";
      target = "/run/ops-secrets";
    };
  };

  # ── No IPv6, anywhere ───────────────────────────────────────────────────────
  networking.enableIPv6 = false;
  boot.kernel.sysctl = {
    "net.ipv6.conf.all.disable_ipv6" = 1;
    "net.ipv6.conf.default.disable_ipv6" = 1;
    # Keep the host virtiofsd's fd use bounded: reclaim cached dentries/inodes
    # aggressively so the guest sends FORGET sooner, releasing the host fd
    # virtiofsd holds per looked-up /nix/store inode. Pairs with the raised host
    # nofile ceiling (fs.nr_open in common.nix) — together they stop the
    # store-share fd exhaustion that made the guest hit "Error 23 / cannot open
    # shared object file" mid-scan.
    "vm.vfs_cache_pressure" = 500;
  };

  # ── DNS ─────────────────────────────────────────────────────────────────────
  # Pin to Mullvad's in-tunnel resolver and DON'T let DHCP install the QEMU
  # user-net resolver (10.0.2.3), which is reachable on the raw NIC. 10.64.0.1 is
  # only routable *inside* the tunnel, so when the tunnel is down DNS simply fails
  # (no leak); when it's up the daemon routes it through. The Mullvad daemon also
  # manages DNS when connected and converges on the same resolver, so this static
  # pin and the daemon agree rather than fight.
  networking.nameservers = [ "10.64.0.1" ];
  services.resolved.enable = false;
  networking.dhcpcd.extraConfig = "nohook resolv.conf";

  # ── Mullvad daemon = the tunnel + the killswitch ────────────────────────────
  # The default package is headless (mullvad CLI + mullvad-daemon, no Electron
  # GUI), which is exactly what a box reached only over SSH wants. The daemon's
  # own firewall ("lockdown mode", set by mullvad-setup below) is the host
  # killswitch: fail-closed, and it persists across a daemon crash/restart.
  services.mullvad-vpn.enable = true;

  # Inbound stays default-drop (NixOS default). We keep nftables ON only for the
  # one Docker-forward backstop below.
  networking.firewall.enable = true;
  networking.nftables.enable = true;

  # ── Docker (Strix sandbox) egress backstop ──────────────────────────────────
  # Mullvad's lockdown reliably covers host OUTPUT, but its handling of forwarded
  # (container) traffic is less certain — and the Strix sandbox runs in Docker.
  # So block the ONE leak path explicitly: any forwarded packet leaving the raw
  # NIC (eth0). Container traffic routed via the tunnel leaves on wg*-mullvad, not
  # eth0, so it's untouched; inter-container traffic and return traffic are
  # untouched; only a container trying to reach the internet around the tunnel
  # (which would exit eth0) is dropped. Keyed on eth0 (the stable physical NIC),
  # so it's independent of the daemon's tunnel interface name and can't break
  # normal operation. This is the only piece of the old hand-rolled killswitch
  # that remains — everything host-side is now the daemon's lockdown.
  networking.nftables.tables.sandbox-killswitch = {
    family = "inet";
    content = ''
      chain forward {
        type filter hook forward priority 0; policy accept;
        oifname "eth0" counter drop
      }
    '';
  };

  # Log in + lock down from the secrets share, every boot (so a vm-reset, which
  # wipes daemon state, comes back fully configured). Idempotent: re-running the
  # `set` commands when already set is a no-op, and login is guarded so reboots
  # within an engagement don't register a new device.
  systemd.services.mullvad-setup = {
    description = "Configure + lock down Mullvad from the secrets share";
    after = [ "mullvad-daemon.service" ];
    requires = [ "mullvad-daemon.service" ];
    wantedBy = [ "multi-user.target" ];
    # The account number lives on the virtiofs `secrets` share; without this the
    # service can race ahead of the mount and skip the login (lockdown still goes
    # on, so no leak — but the tunnel never comes up until you log in by hand).
    unitConfig.RequiresMountsFor = [ "/run/ops-secrets" ];
    path = [ config.services.mullvad-vpn.package ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      set -u
      login_problem=""
      # Wait for the daemon's management socket.
      for _ in $(seq 1 30); do mullvad status >/dev/null 2>&1 && break; sleep 1; done

      # Lockdown FIRST — the killswitch is on before anything else. Mullvad always
      # permits its own API through lockdown, so the login below still works.
      mullvad lockdown-mode set on
      mullvad auto-connect set on
      # Allow local/private ranges outside the tunnel so the Strix host process
      # can reach its sandbox/Caido containers (172.x) and DHCP works (10.0.2.x).
      # This permits ONLY private LAN destinations, never public internet, so it
      # is not a real-IP leak path.
      mullvad lan set allow

      # Log in only if not already (each login burns a device slot — see header).
      # NB: `mullvad account get` EXITS 0 even when logged OUT (it just prints
      # "Not logged in"), so test the text, not the exit code — else the login is
      # always skipped and the tunnel never comes up.
      if mullvad account get 2>&1 | grep -qi "not logged in"; then
        # RequiresMountsFor orders us after the secrets mount; wait defensively
        # in case it's still settling.
        for _ in $(seq 1 20); do [ -r /run/ops-secrets/mullvad-account ] && break; sleep 1; done
        if [ -r /run/ops-secrets/mullvad-account ]; then
          if mullvad account login "$(tr -dc '0-9' < /run/ops-secrets/mullvad-account)"; then
            mullvad connect || true
          else
            login_problem="login FAILED — wrong number, or the account is at its 5-device limit (revoke a stale device)"
          fi
        else
          login_problem="/run/ops-secrets/mullvad-account missing (host: ~/.config/redteam/secrets/mullvad-account)"
        fi
      fi

      # Tunnel shape: multihop + DAITA, pinned to EUROPE so the path never
      # wanders off-continent. An unpinned `location any` once routed
      # Slovenia -> Singapore -> Australia (~560ms connect RTT, ~13 Mbit/s);
      # pinning both legs to the EU cut that to ~80ms / ~34 Mbit/s with multihop
      # AND DAITA still on (measured 2026-12-05). Pick two DISTINCT random
      # European countries for exit + entry each boot, for exit-IP variety.
      # NB: with daita-direct-only off, DAITA auto-selects a DAITA-capable entry
      # and co-locates it near the exit, so it may OVERRIDE the entry pin to a
      # nearby EU DAITA relay (e.g. we asked ch, got de next to a de exit) —
      # still EU, still fast. The EXIT pin (`location`) is the real lever;
      # `vpn-relay [cc]` changes it at runtime. `europeanCodes` is the shared
      # list that also backs vpn-relay.
      codes=(${lib.concatMapStringsSep " " (c: "\"${c}\"") europeanCodes})
      exit_cc="''${codes[$((RANDOM % ''${#codes[@]}))]}"
      entry_cc="$exit_cc"
      while [ "$entry_cc" = "$exit_cc" ]; do
        entry_cc="''${codes[$((RANDOM % ''${#codes[@]}))]}"
      done
      mullvad tunnel set daita on || true
      mullvad tunnel set daita-direct-only off || true
      mullvad relay set multihop on || true
      mullvad relay set entry location "$entry_cc" || true
      mullvad relay set location "$exit_cc" || true

      mullvad connect || true

      # Fail the unit LAST, never early: everything above (lockdown first of
      # all) must run even when the login can't. A failed unit shows in
      # `systemctl --failed` and trips the login warning in interactiveShellInit
      # below; the dependents only `want` this unit, so they still start (and
      # stay fail-closed with no tunnel). Lockdown is on either way.
      if [ -n "$login_problem" ]; then
        echo "mullvad-setup: not logged in: $login_problem. Lockdown stays ON, so all egress is blocked." >&2
        exit 1
      fi
    '';
  };

  # ── Rotating-exit SOCKS proxy service ───────────────────────────────────────
  # glider serves a local SOCKS5 on :1080 and round-robins each new connection
  # across the EU relay-SOCKS pool (regenerated by vpn-pool-gen on every start).
  # Reach it at 127.0.0.1:1080 from the host (`rot`/`rotsh`) and at
  # host.docker.internal:1080 from the Strix sandbox. Ordered after the tunnel is
  # configured; if the tunnel is down the upstreams are unreachable (fail-closed).
  systemd.services.vpn-rotator = {
    description = "Rotating-exit SOCKS5 over Mullvad per-relay proxies (round-robin)";
    after = [
      "mullvad-setup.service"
      "docker.service"
    ];
    wants = [ "mullvad-setup.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStartPre = "${vpnPoolGen}/bin/vpn-pool-gen";
      ExecStart = "${pkgs.glider}/bin/glider -config /run/vpn-pool/glider.conf";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  # Sticky exits: pick distinct EU relays (oneshot), then one glider per sticky
  # port serving a STABLE single-relay exit. `sticky-swap` restarts these to
  # re-roll. Kept separate from vpn-rotator so a pool refresh never disturbs them.
  systemd.services.vpn-sticky-gen = {
    description = "Pin each sticky port to a distinct EU relay (stable exit IPs)";
    after = [ "mullvad-setup.service" ];
    wants = [ "mullvad-setup.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${vpnStickyGen}/bin/vpn-sticky-gen";
    };
  };
  systemd.services.vpn-sticky-1081 = mkStickyService 1081;
  systemd.services.vpn-sticky-1082 = mkStickyService 1082;
  systemd.services.vpn-sticky-1083 = mkStickyService 1083;

  # /run/vpn-pool holds the generated glider configs; create it up front so the
  # generators and services don't depend on each other's ordering to make it.
  systemd.tmpfiles.settings."10-vpn-pool"."/run/vpn-pool".d = {
    mode = "0755";
    user = "root";
    group = "root";
  };

  # Open the rotator (:1080) and the sticky ports ONLY on the Docker bridge (so the
  # Strix sandbox reaches them at host.docker.internal:<port>). eth0 stays dropped —
  # these ports are NOT in the global allowedTCPPorts; only this per-interface allow
  # opens them, and only on docker0.
  networking.firewall.interfaces.docker0.allowedTCPPorts = [ 1080 ] ++ stickyPorts;

  # Confirmation + manual exit control.
  environment.systemPackages = with pkgs; [
    preflight # `opcheck` — fail-closed preflight before you operate
    llmUsage # `llm-usage` — per-account usage/limits for every pooled subscription
    vpnRelay # `vpn-relay [cc]` — change the Mullvad exit (alias: `vpnrelay`)
    # --- rotating-exit IP (no-reconnect rotation via per-relay SOCKS) ---
    euRelaySocks # `eu-relay-socks` — list EU relay SOCKS hostnames (debug helper)
    vpnPoolGen # `vpn-pool-gen` — (re)build the round-robin EU relay pool
    vpnPoolRefresh # `vpn-pool-refresh` — re-pull the pool + restart the rotator
    vpnStickyGen # `vpn-sticky-gen` — pin the sticky ports to distinct EU relays
    stickySwap # `sticky-swap` — re-roll the sticky exits to fresh stable IPs
    poolcheck # `poolcheck` — prove the rotator exits via Mullvad AND rotates
    glider # the SOCKS5 load-balancer (runs the rotator + sticky services)
    proxychains-ng # `proxychains4 -q <tool>` for tools that ignore ALL_PROXY
    # --- housekeeping / confirmation ---
    curl
    jq
    tcpdump
    # --- operating basics (lean on purpose; extend per engagement) ---
    tmux
    zellij
    neovim # nightly (0.13), via the overlay added to this VM in flake.nix — the
    # shared nvim/ config (installed into ~/.config/nvim by nvim-config.service)
    # needs vim.pack, which only exists on 0.13+.
    git
    ripgrep
    fzf # general fuzzy selection
    python3
    uv # Strix installs with `uv tool install strix-agent`
    opencodeOps # AI coding agent (wrapped: drops a keyless shared server — see
    # opencodeOps above). Providers: the built-in `zai-coding-plan`
    # (z.ai GLM, reads ZHIPU_API_KEY from the secrets share, sourced below),
    # `opencode-go` (DeepSeek-V4.1-Flash etc. on account A — OPENCODE_API_KEY is
    # surfaced from OPENCODE_API_KEY_A in interactiveShellInit below), and
    # `ollama` / `ollama-desktop` (qwen4-abliterated-coding on the laptop's or
    # the desktop's Ollama, via host-side guestfwds — see opencodeConfig).
    llmClients.qwen-code # `qwen` — Qwen Code, same two Ollama models as opencode
    # (shared settings baked into the wrapper; see ../llm-clients.nix).
    openssh
    xauth # X11 forwarding cookie handling for `ssh -Y` (the browser)
    clipcopy # `… | clipcopy` — onto the host clipboard (see its definition)
    clippaste # `clippaste` — the host clipboard to stdout
  ];

  environment.shellAliases.vpnrelay = "vpn-relay";

  # nvim's `+`/`*` registers ('unnamedplus' in the shared config) and zellij's
  # copy-on-select use the host clipboard bridge (clipcopy above). The nvim part
  # is a system-wide sysinit, so the shared nvim/ config stays VM-agnostic.
  # Zellij has no system config dir, so ZELLIJ_CONFIG_FILE points at this one —
  # which also means a ~/.config/zellij/config.kdl in here would be ignored.
  environment.etc."xdg/nvim/sysinit.vim".text = ''
    let g:clipboard = {
          \ 'name': 'host (clipcopy/clippaste)',
          \ 'copy': {'+': 'clipcopy', '*': 'clipcopy'},
          \ 'paste': {'+': 'clippaste', '*': 'clippaste'},
          \ 'cache_enabled': 0,
          \ }
  '';
  environment.etc."zellij/config.kdl".text = ''
    copy_command "clipcopy"
  '';
  environment.variables.ZELLIJ_CONFIG_FILE = "/etc/zellij/config.kdl";

  # ── Strix (AI pentest agent) ─────────────────────────────────────────────────
  # Not in nixpkgs. It is installed AUTOMATICALLY on first boot by the
  # strix-install service below (no manual `uv tool install`). Docker is its
  # sandbox runtime. Because the whole VM is the tunnel boundary we DON'T need the
  # old host-side strix-vpn network split — Strix uses the default Docker network,
  # its container egress is backstopped by the forward chain above, and its LLM/
  # OpenCode calls (host-side in the VM) also go through the Mullvad tunnel like
  # everything else. The OpenCode key (OPENCODE_API_KEY) comes from the shared
  # secrets mount, sourced below.
  virtualisation.docker.enable = true;

  # nix-ld: `uv tool install strix-agent` downloads a prebuilt, generic-linux
  # CPython and installs manylinux wheels (pydantic-core, etc.) — all dynamically
  # linked FHS binaries. NixOS can't exec those without nix-ld, so WITHOUT this
  # strix-install dies with "Could not start dynamically linked executable" and
  # strix never lands in ~/.local/bin. The laptop has nix-ld via common.nix (not
  # imported here). This is the CLI subset uv's CPython and Strix's wheels need —
  # no GUI stack (Caido and the browser run in-container / are nixpkgs-linked).
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      stdenv.cc.cc.lib
      glibc
      zlib
      openssl
      libffi
      ncurses
      readline
      bzip2
      xz
      sqlite
      util-linux
      glib
      libxml2
      libxslt
    ];
  };

  # Install strix-agent on first boot (and again automatically after `vm-reset`,
  # since /home is wiped with the overlay). It lands in ~/.local/bin and persists
  # across reboots within an engagement. Runs AFTER the tunnel is configured so
  # the PyPI pull egresses via Mullvad; if the tunnel is down it fails and retries
  # next boot. On a fresh box give it a minute before the first `strix` (watch
  # with `systemctl status strix-install`).
  systemd.services.strix-install = {
    description = "Install strix-agent (uv tool) on first boot";
    after = [
      "mullvad-setup.service"
      "network-online.target"
    ];
    wants = [
      "mullvad-setup.service"
      "network-online.target"
    ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "operator";
      RemainAfterExit = true;
    };
    environment = {
      HOME = "/home/operator";
      SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      # Pin the interpreter uv fetches to 3.12 (what the laptop runs strix on);
      # uv otherwise grabs the newest (3.15), which Strix isn't proven against.
      UV_PYTHON = "3.12";
    };
    path = [ pkgs.uv ];
    script = ''
      if [ ! -x "$HOME/.local/bin/strix" ]; then
        uv tool install strix-agent
      fi
    '';
  };

  # ── Strix LLM pool (LiteLLM proxy over the OpenCode-Go accounts) ─────────────
  # Fronts every OPENCODE_API_KEY_* as one DeepSeek-V4.1-Flash pool on loopback
  # :${toString strixPoolPort}, round-robining + retrying a usage-capped (402/429)
  # account onto the rest (see strixLlmPool in the let block). The strix()
  # wrapper points here and refuses to launch if it's down. Runs as root so it
  # can always read the 9p secrets mount; listens on 127.0.0.1 only. Upstream
  # opencode.ai calls egress through Mullvad with everything else — if the tunnel
  # is down they fail closed, so a scan can't leak around the killswitch via the
  # proxy. LITELLM_LOCAL_MODEL_COST_MAP skips LiteLLM's startup cost-map fetch.
  systemd.services.strix-llm-pool = {
    description = "LiteLLM proxy pooling OpenCode-Go keys for Strix (loopback 127.0.0.1:${toString strixPoolPort})";
    after = [
      "mullvad-setup.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    environment = {
      HOME = "/root";
      LITELLM_LOCAL_MODEL_COST_MAP = "True";
      SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      # Makes strix_sanitize.py (the empty-content pre-call hook) importable for
      # the litellm_settings.callbacks entry in the generated config.
      PYTHONPATH = "${strixSanitizer}";
      # Strong master key (LiteLLM refuses to start without one / rejects weak ones);
      # the strix() wrapper sends this same value as LLM_API_KEY. Loopback-only token.
      LITELLM_MASTER_KEY = strixPoolKey;
    };
    serviceConfig = {
      # Free the pool port before starting: a live upgrade can leave an orphaned
      # litellm worker holding :${toString strixPoolPort} (its cmdline has no
      # "litellm", so pkill -f misses it), and litellm then silently binds a RANDOM
      # port while the stale old-key instance keeps answering on :${toString strixPoolPort}
      # → Strix gets 401. Kill whatever holds the port, by PID (name-agnostic).
      # Always exits 0 so it never blocks startup (nothing to kill on a clean boot).
      ExecStartPre = pkgs.writeShellScript "strix-llm-pool-free-port" ''
        for pid in $(${pkgs.iproute2}/bin/ss -ltnpH 2>/dev/null \
          | ${pkgs.gnugrep}/bin/grep '127.0.0.1:${toString strixPoolPort}' \
          | ${pkgs.gnugrep}/bin/grep -oE 'pid=[0-9]+' \
          | ${pkgs.coreutils}/bin/cut -d= -f2 \
          | ${pkgs.coreutils}/bin/sort -u); do
          kill -9 "$pid" 2>/dev/null || true
        done
        exit 0
      '';
      ExecStart = lib.getExe strixLlmPool;
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  # ── Shared neovim config ────────────────────────────────────────────────────
  # Install the repo's nvim/ config (the SAME one the laptop/desktop run) into
  # the operator's home on first boot, as a WRITABLE copy. It can't be a store
  # symlink: `vim.pack` (the built-in plugin manager this config uses, Neovim
  # 0.13+) writes nvim-pack-lock.json next to init.lua whenever it installs or
  # updates a plugin, and a read-only store path fails that with EROFS — the same
  # reason the laptop symlinks it out-of-store (see modules/home/neovim.nix). We
  # COPY rather than share the host repo so the VM's lockfile churn never touches
  # the host working tree (and so the box carries no repo path). The nightly
  # neovim the config needs comes from the overlay added to this VM in flake.nix;
  # plugins clone on the first `nvim` launch, egressing via the tunnel. Copy-once
  # (guarded on init.lua): it persists on the overlay and your edits survive
  # reboots, and a `vm-reset` restores it fresh from the rebuilt image. NB: LSP
  # servers aren't shipped here (no common.nix) — the editor, plugins and theme
  # work without them; add servers to systemPackages per engagement if you want.
  systemd.services.nvim-config = {
    description = "Install the shared neovim config into operator's home";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "operator";
      RemainAfterExit = true;
    };
    path = [ pkgs.coreutils ];
    script = ''
      dst=/home/operator/.config/nvim
      if [ ! -e "$dst/init.lua" ]; then
        mkdir -p /home/operator/.config
        rm -rf "$dst"
        cp -rT --no-preserve=mode,ownership ${../../nvim} "$dst"
      fi
    '';
  };

  # Reuse the exact Caido-readiness patch from the home setup (single source).
  environment.etc."strix/pythonpath/sitecustomize.py".source = ./strix-caido-readiness.py;

  # ── Strix rotation Skill ────────────────────────────────────────────────────
  # Teaches the agent that a rotating-exit SOCKS proxy exists and WHEN to use it
  # (rotate for high-volume discovery / on rate limits; keep the stable tunnel IP
  # for authenticated/multi-step exploitation so sessions don't break). Strix does
  # NOT auto-load custom skills, so the strix() wrapper force-loads it with
  # `--skills operator/ip_rotation` (STRIX_SKILLS_DIR=/etc/strix/skills, set there).
  # `description` frontmatter is mandatory — it's what the agent sees in the catalog.
  environment.etc."strix/skills/operator/ip_rotation.md".text = ''
    ---
    name: ip_rotation
    description: A local rotating SOCKS proxy that changes your source exit IP per connection. Use it whenever you need to rotate your IP — e.g. when a target rate-limits, throttles or blocks your IP. Keep the stable tunnel IP for authenticated or multi-step steps.
    ---

    # IP rotation via the rotating SOCKS proxy

    A rotating-exit SOCKS5 proxy is available at `host.docker.internal:1080`. Each new
    connection through it egresses from a different Mullvad exit IP (round-robin),
    with no reconnect and no pause. Every exit is a Mullvad relay — authorized
    infrastructure, not a real-IP leak.

    ## Use it when you need to
    Reach for it whenever rotating your source IP would help — you are the judge.
    Typical cases:
    - A target rate-limits, throttles, or blocks your IP (429 / 403 / "rate limited").
    - High-volume discovery/fuzzing where one source IP would trip a per-IP limit.
    - You want to spread requests so no single source IP stands out.

    ## When NOT to use it (use a STABLE exit instead)
    - Authenticated sessions or any multi-step exploit chain (login -> CSRF -> action):
      the per-connection IP change breaks sessions and trips anti-fraud. Use a stable
      exit (below), not the rotating `:1080`.
    - Raw-socket or UDP scans (nmap -sS/-sU, masscan): SOCKS cannot carry them; they
      exit the normal tunnel regardless.

    ## Need a stable IP? (authenticated / multi-step work)
    There are stable single-relay exits at `host.docker.internal:1081`, `:1082`,
    `:1083`. Each is ONE fixed Mullvad exit IP (no rotation), so a session stays on
    the same IP. Use one for stateful work:

        ALL_PROXY=socks5h://host.docker.internal:1081 <command>

    If that stable IP gets rate-limited or blocked, switch to the next port
    (`:1082`, then `:1083`) for a fresh stable IP — no reconnect, nothing else is
    disrupted. (The plain tunnel, i.e. no proxy at all, is also a stable exit.)

    ## How to use it (from the terminal tool)
    Set the proxy for that one command's environment:

        ALL_PROXY=socks5h://host.docker.internal:1080 <command>

    e.g.

        ALL_PROXY=socks5h://host.docker.internal:1080 ffuf -w words.txt -u https://target/FUZZ

    For tools that ignore ALL_PROXY, use the tool's own flag, e.g.
    `--proxy socks5h://host.docker.internal:1080`.

    ## Confirm rotation is live

        curl --socks5-hostname host.docker.internal:1080 https://am.i.mullvad.net/json

    Run it twice: `mullvad_exit_ip` must be true and the `ip` should differ.
  '';

  # The default Strix instruction, written to /etc/strix/instruction.md (content
  # in strixInstruction, in the let block above). The strix() wrapper passes it as
  # --instruction-file /etc/strix/instruction.md unless you supply your own
  # --instruction/--instruction-file or set STRIX_FOCUS=0 for a run.
  environment.etc."strix/instruction.md".text = strixInstruction;

  # proxychains config for host tools that ignore ALL_PROXY (used by `rot`/`rotsh`
  # via `proxychains4 -q`). Points at the local rotator; proxy_dns resolves at the
  # exit so lookups don't sidestep the rotation.
  environment.etc."proxychains.conf".text = ''
    strict_chain
    proxy_dns
    tcp_read_time_out 15000
    tcp_connect_time_out 8000
    [ProxyList]
    socks5 127.0.0.1 1080
  '';

  # Link ~/.strix/cli-config.json to the host-provided key: drop it at
  # ~/.config/redteam/secrets/strix-cli-config.json on the host.
  systemd.tmpfiles.rules = [
    "d /home/operator/.strix 0700 operator users -"
    "L+ /home/operator/.strix/cli-config.json - - - - /run/ops-secrets/strix-cli-config.json"
    # opencode config: the shared provider list (laptop + desktop Ollama via
    # host-side guestfwds — see opencodeConfig + forwardPorts). Regenerated
    # each boot, so it survives a vm-reset (which wipes the overlay/home).
    "d /home/operator/.config 0755 operator users -"
    "d /home/operator/.config/opencode 0755 operator users -"
    "L+ /home/operator/.config/opencode/opencode.json - - - - ${opencodeConfig}"
  ];

  # The `strix` wrapper (Strix runs only in this VM; the host has none). One
  # model, one backend, by request: DeepSeek-V4.1-Flash on OpenCode Go, served by
  # the local strix-llm-pool proxy (loopback :${toString strixPoolPort}) that
  # pools every OpenCode-Go account and fails a usage-capped one over to the rest
  # (see strixLlmPool / systemd.services.strix-llm-pool). No provider selector, no
  # model picker, no per-account switch — add capacity by adding keys to the
  # secrets env, not models here. The wrapper also makes a throwaway per-run
  # config copy (keeps the shared key pristine), puts the Caido patch on
  # PYTHONPATH, and — unique to the VM — gates on a fail-closed `opcheck` so a scan
  # never launches unless egress is confirmed on the Mullvad tunnel.
  environment.interactiveShellInit = ''
    # Say so at login when mullvad-setup failed (no account login): otherwise
    # the box just looks broken, with every connection blocked by the lockdown.
    if systemctl is-failed --quiet mullvad-setup.service; then
      echo "WARNING: Mullvad is NOT logged in, so the killswitch is blocking ALL traffic." >&2
      journalctl -b -u mullvad-setup.service -o cat --no-pager 2>/dev/null | grep 'not logged in:' | tail -1 >&2
      echo "         Fix the number on the host, then: sudo systemctl restart mullvad-setup" >&2
    fi
    export PATH="$HOME/.local/bin:$PATH" # uv tool install lands here
    # Secrets from the host mount (OPENCODE_API_KEY_A/_B/… — the pool, read by the
    # strix-llm-pool service — plus any other env). Sourced here so the `opencode`
    # CLI and any manual tooling in the shell see them too; strix() itself no
    # longer touches the keys (the pool proxy holds them).
    [ -r /run/ops-secrets/env ] && . /run/ops-secrets/env
    # opencode (the AI coding agent — the `opencode` command, NOT strix) reads the
    # bare OPENCODE_API_KEY; the secrets env only defines the per-account
    # OPENCODE_API_KEY_A/_B, so surface account A's key under the name opencode
    # expects. strix() ignores this (it talks to the pool proxy, not opencode.ai
    # directly), so changing it never affects a scan.
    export OPENCODE_API_KEY="''${OPENCODE_API_KEY_A:-''${OPENCODE_API_KEY:-}}"

    # Where Strix looks for custom skills (the ip_rotation skill lives here). The
    # strix() wrapper force-loads it, since Strix doesn't auto-load custom skills.
    export STRIX_SKILLS_DIR="/etc/strix/skills"

    # Give each sandbox command 300s instead of Strix's stock 120s: long tools
    # (nmap, ffuf, fuzzing) were being killed at 2 min, which blinds the agent to
    # whatever they'd have found. 300 is upstream's own recommended value. Default-
    # assigned, so the secrets `env` or an inline `STRIX_SANDBOX_EXECUTION_TIMEOUT=…
    # strix …` still overrides it; the strix() child inherits it from this shell.
    : "''${STRIX_SANDBOX_EXECUTION_TIMEOUT:=300}"
    export STRIX_SANDBOX_EXECUTION_TIMEOUT

    # Context-window cap. Strix sizes the window from litellm.get_model_info() of
    # STRIX_LLM, which is "openai/deepseek" (the pool group) — litellm can't
    # resolve it, so Strix falls back to STRIX_CONTEXT_FALLBACK_TOKENS (its own
    # default 200k). The opencode-go / CommandCode coding endpoints ADVERTISE 1M
    # context but enforce far less, so at a 200k target Strix let history grow past
    # the real cap and the provider 400'd ("more tokens than this model's maximum
    # context length"; it surfaces as a litellm BadRequestError, which Strix's
    # reactive compaction doesn't catch, so the run just stops). Cap the window low
    # enough that input + reserved output stays under the real limit. Default-
    # assigned, so the secrets `env` or an inline override still wins; lower it
    # further if 400s return.
    : "''${STRIX_CONTEXT_FALLBACK_TOKENS:=120000}"
    export STRIX_CONTEXT_FALLBACK_TOKENS

    # ── Rotating-exit helpers for YOUR manual tools ───────────────────────────
    # `rot <cmd>` runs one command through the local rotating SOCKS proxy (a fresh
    # exit IP per connection); `rotsh` drops you into a subshell where everything
    # is routed through it. Scoped to the wrapped command only — model/control
    # traffic is never captured (no global proxy is set). Raw-socket/UDP tools
    # can't be proxied; for those use `vpn-relay` to move the tunnel exit instead.
    rot() {
      ALL_PROXY="socks5h://127.0.0.1:1080" all_proxy="socks5h://127.0.0.1:1080" \
      HTTPS_PROXY="socks5h://127.0.0.1:1080" https_proxy="socks5h://127.0.0.1:1080" \
      HTTP_PROXY="socks5h://127.0.0.1:1080" http_proxy="socks5h://127.0.0.1:1080" \
        "$@"
    }
    rotsh() {
      echo "rotsh: all traffic in this shell routes through the rotating exit (exit to leave)"
      env ALL_PROXY="socks5h://127.0.0.1:1080" all_proxy="socks5h://127.0.0.1:1080" \
          HTTPS_PROXY="socks5h://127.0.0.1:1080" https_proxy="socks5h://127.0.0.1:1080" \
          HTTP_PROXY="socks5h://127.0.0.1:1080" http_proxy="socks5h://127.0.0.1:1080" \
          "''${SHELL:-/run/current-system/sw/bin/bash}"
    }

    strix() {
      opcheck || { echo "strix: refusing to launch — egress not confirmed on Mullvad." >&2; return 1; }
      # Strix leaves every finished run's sandbox container behind (Exited), with
      # its writable layer — 31 of them filled the 50 GiB root disk and SQLite
      # died with "disk I/O error". Remove the stopped ones before each run.
      # Matched by image NAME, any tag (`--filter ancestor=` without a tag only
      # matches :latest); only exited/dead, so a concurrent scan's sandbox
      # (running, or still "created") is never touched. Reports are in
      # ~/strix_runs, not the container, so nothing of value goes with it.
      local stale
      stale=$(docker ps -a --filter status=exited --filter status=dead \
                --format '{{.ID}} {{.Image}}' 2>/dev/null \
              | awk '$2 ~ /^ghcr\.io\/usestrix\/strix-sandbox(:|$)/ {print $1}')
      [ -n "$stale" ] && docker rm $stale >/dev/null
      # Force-load the custom IP-rotation skill into the root agent (Strix won't
      # auto-load custom skills). Skip if you pass your own --skills — then add
      # operator/ip_rotation to your list yourself. Coexists with --instruction*.
      # NB: only hunter/tool/tech/framework skills + operator/ip_rotation are
      # loadable via --skills. Strix's internal analysis skills (severity
      # calibration, counterevidence) are NOT --skills-loadable — the agents
      # apply them on their own, and the access-focus instruction below reinforces
      # them. Passing them to --skills makes strix reject the lot and refuse to
      # launch for EVERY provider (that was the 2026-12-20 breakage — don't).
      case " $* " in
        *" --skills "*|*" --skills="*) : ;;
        *) set -- --skills operator/ip_rotation "$@" ;;
      esac
      # Default instruction (the task + guardrails), injected as --instruction-file
      # /etc/strix/instruction.md (content in strixInstruction / environment.etc).
      # Default ON; suppressed when you supply your own --instruction/
      # --instruction-file, or set STRIX_FOCUS=0 for a run.
      case " $* " in
        *" --instruction "*|*" --instruction="*|*" --instruction-file "*|*" --instruction-file="*) : ;;
        *) [ "''${STRIX_FOCUS:-1}" != 0 ] \
             && set -- --instruction-file /etc/strix/instruction.md "$@" ;;
      esac
      # Raise the per-agent step budget from Strix's default 500 so deep scans
      # aren't force-stopped mid-work (one turn = one model response + its tool
      # round; this is per agent, not the whole run). Pass your own --max-turns to
      # override. Pairs with the longer sandbox timeout above.
      case " $* " in
        *" --max-turns "*|*" --max-turns="*) : ;;
        *) set -- --max-turns 1000 "$@" ;;
      esac
      local cfg pp rc
      pp="/etc/strix/pythonpath''${PYTHONPATH:+:$PYTHONPATH}"
      # The LLM backend is the pooled DeepSeek-V4.1-Flash proxy on loopback
      # (strix-llm-pool.service). It must be up — refuse with a clear message
      # rather than let strix die on a connection-refused mid-launch. curl is on
      # the global PATH; /health/liveliness is LiteLLM's own readiness endpoint.
      if ! curl -sf -o /dev/null --max-time 3 \
           "http://127.0.0.1:${toString strixPoolPort}/health/liveliness" 2>/dev/null; then
        echo "strix: LLM pool not reachable on 127.0.0.1:${toString strixPoolPort} — the strix-llm-pool service isn't up." >&2
        echo "       Check it with:  systemctl status strix-llm-pool  (and journalctl -u strix-llm-pool)." >&2
        return 1
      fi
      cfg=$(mktemp --tmpdir strix-config.XXXXXX.json) || return 1
      cp ~/.strix/cli-config.json "$cfg" 2>/dev/null || echo '{"env":{}}' >"$cfg"
      # One backend, by request: DeepSeek-V4.1-Flash via the pool proxy. STRIX_LLM
      # names the proxy's model group (openai/deepseek); the proxy fans it out
      # across every pooled key (OpenCode-Go + CommandCode). LLM_API_KEY is the
      # proxy's master key (loopback-only), not a provider credential — those live
      # in the proxy. Must match the service's LITELLM_MASTER_KEY (= strixPoolKey).
      PYTHONPATH="$pp" \
      STRIX_TELEMETRY=0 \
      STRIX_LLM="openai/deepseek" \
      STRIX_API_TYPE=chat_completions \
      LLM_API_BASE="http://127.0.0.1:${toString strixPoolPort}/v1" \
      LLM_API_KEY="${strixPoolKey}" \
        command strix --config "$cfg" "$@"
      rc=$?
      rm -f "$cfg"
      return $rc
    }
  '';

  # ── Headless access (SSH in from the host) ──────────────────────────────────
  # graphics=false below means QEMU opens NO GUI window and the serial console
  # no longer floods your shell; you reach the box over SSH instead. QEMU user-
  # net forwards host 127.0.0.1:2222 -> guest :22 (host.address below — QEMU's
  # default "" binds 0.0.0.0, i.e. every host interface). The killswitch needs no
  # change: an inbound SSH connection's replies are `ct state established`, which
  # Mullvad's lockdown and the forward backstop both already allow. Password auth
  # is on (operator/operator); that's fine ONLY because the port is loopback-only —
  # operator has passwordless sudo and can read the Mullvad account + API keys.
  #
  # sshd starts after mullvad-setup, so on the first boot after `vm-reset` (no
  # persisted lockdown yet) you can't get a shell until the killswitch is armed.
  # `after` only orders: if mullvad-setup fails, sshd still starts (no lockout).
  systemd.services.sshd.after = [ "mullvad-setup.service" ];
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = true;
      PermitRootLogin = "no";
      # Let `ssh -Y` carry a single GUI app's window (Firefox) to your host's
      # display. This forwards the DISPLAY only — the browser's *traffic* still
      # originates in the VM and exits the tunnel. See the Browser section below.
      X11Forwarding = true;
    };
  };
  networking.firewall.allowedTCPPorts = [ 22 ];
  virtualisation.forwardPorts = [
    {
      from = "host";
      host.address = "127.0.0.1"; # default "" = 0.0.0.0 (LAN-reachable)
      host.port = 2222;
      guest.port = 22;
    }
    {
      # Desktop Ollama reachability WITHOUT a hole in the Mullvad killswitch.
      # `from = "guest"` makes QEMU run `nc` ON THE HOST (the laptop) to
      # 100.87.245.34:11434 (the desktop's Tailscale IP) whenever the guest
      # connects to 10.0.2.100:11434. So the model request egresses the LAPTOP
      # over Tailscale to the desktop GPU — it never touches the VM's Mullvad
      # tunnel — and inside the VM the destination is a private 10.x address that
      # `lan set allow` already permits, so the killswitch stays fail-closed for
      # everything else (Strix target traffic still exits only via Mullvad).
      # opencode points at http://10.0.2.100:11434 (see opencodeConfig above).
      # NB: if you ever also run Mullvad on the LAPTOP, its killswitch must allow
      # Tailscale (the pending laptop Mullvad+Tailscale split) or this host-side
      # hop breaks. Update the IP here if the desktop's Tailscale address changes.
      from = "guest";
      proto = "tcp";
      guest.address = "10.0.2.100";
      guest.port = 11434;
      host.address = "100.87.245.34";
      host.port = 11434;
    }
    {
      # The LAPTOP's own Ollama (the "Ollama (local)" provider), same trick:
      # host-side `nc` to the host's loopback, where Ollama listens. Needs the
      # host's Ollama running — on the GPU only in the laptop's `nvidia` boot.
      from = "guest";
      proto = "tcp";
      guest.address = "10.0.2.101";
      guest.port = 11434;
      host.address = "127.0.0.1";
      host.port = 11434;
    }
  ];

  # ── Browser (manual web testing, cookie injection, "browse as the victim") ───
  # A hardened Firefox baked into the image. It RUNS in the VM — so its traffic
  # exits the Mullvad tunnel and its profile/cookies/fingerprint/any exploit stay
  # inside the disposable box — and merely DISPLAYS on your host over `ssh -Y`
  # (the `vm-gui` alias). The prefs below are applied to EVERY profile via
  # Firefox's autoconfig, so the browser is hardened the instant it launches;
  # there's nothing to toggle per session, and nothing happens "at ssh time".
  #
  # Profile lives at /home/operator/.mozilla (persists across reboots on the
  # overlay, dies on `vm-reset`) — never your real Firefox. To browse as a victim:
  # launch firefox, open devtools ▸ Storage ▸ Cookies, paste the session cookie,
  # reload. (resistFingerprinting is deliberately OFF — for adversary emulation a
  # vanilla browser blends in; an RFP'd one is itself a tell.)
  programs.firefox = {
    enable = true;
    preferences = {
      "media.peerconnection.enabled" = false; # no WebRTC local-IP leak
      "browser.safebrowsing.malware.enabled" = false; # never hand the target's
      "browser.safebrowsing.phishing.enabled" = false; # URLs to Google Safe
      "browser.safebrowsing.downloads.enabled" = false; # Browsing
      "geo.enabled" = false; # no geolocation
      "network.prefetch-next" = false; # no speculative fetches that
      "network.dns.disablePrefetch" = true; # dodge the proxy or tip off
      "network.predictor.enabled" = false; # the target before you click
      "network.captive-portal-service.enabled" = false; # no Mozilla beacons
      "network.connectivity-service.enabled" = false; # leaking outside the op
      "toolkit.telemetry.enabled" = false;
      "datareporting.healthreport.uploadEnabled" = false;
      "extensions.pocket.enabled" = false;
      "network.proxy.socks_remote_dns" = true; # if you SOCKS it, resolve remotely
      "browser.aboutConfig.showWarning" = false;
    };
    preferencesStatus = "locked";
  };

  # Forwarded X11 has no host GPU to talk to; force software GL so Firefox renders
  # over the SSH display instead of dying in a GLX-over-network error.
  environment.variables.LIBGL_ALWAYS_SOFTWARE = "1";

  # A browser with no fonts renders tofu boxes; ship a small, neutral set.
  fonts.enableDefaultPackages = true;
  fonts.packages = with pkgs; [
    dejavu_fonts
    liberation_ttf
  ];

  # ── VM sizing / console ─────────────────────────────────────────────────────
  virtualisation.memorySize = 24576; # 24 GiB (host has 31 GiB; the VM gets the
  # lion's share since the desktop runs nothing else heavy — turn the VM off
  # (vm-stop) before gaming to hand the RAM back). Host keeps ~7 GiB + its own
  # swap/zram, so clickhouse/mysql/sway stay comfortable.
  virtualisation.cores = 6; # 6 of the 5800X's 16 threads (was 4; the Strix
  # sandbox churn + 2 concurrent scans drove the 4-core run queue to load ~37).
  # The guest has NO swap device — redteam-vm.nix does not import common.nix, so
  # it misses the host zramSwap. Under a heavy scan that left nowhere to spill and
  # the guest OOM-killed Chromium in a loop *at* the RAM cap (the real cause of the
  # thrash, not the cap itself). zram is a compressed in-RAM swap safety valve:
  # bursts compress instead of triggering the OOM killer. 25% keeps it modest.
  zramSwap = {
    enable = true;
    memoryPercent = 25;
  };
  # Root overlay (ops.qcow2) cap. 8 GB was too small: Docker's Strix-sandbox +
  # Caido images, the uv-installed CPython 3.12 + strix-agent wheels, and the
  # per-scan ~/strix_runs all land here and filled it (ENOSPC mid-scan). The
  # qcow2 is sparse/thin-provisioned, so this larger virtual size only costs host
  # disk as it's actually used — raise further if big engagements need it.
  virtualisation.diskSize = 51200; # 50 GiB
  virtualisation.graphics = false; # headless: no GUI window, no console spam — SSH in (above)

  # Hush the store copy of the disk image path; keep the overlay in the cwd.
  virtualisation.useDefaultFilesystems = true;

  system.stateVersion = "25.11";
}
