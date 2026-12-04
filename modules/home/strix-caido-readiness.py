"""Strix sitecustomize: runtime patches auto-loaded into Strix via PYTHONPATH.

This file is imported as ``sitecustomize`` and carries two INDEPENDENT patches,
each a no-op unless its trigger is present, so it is harmless on any other
interpreter: (1) ``_widen_caido_readiness`` — the Caido readiness window below;
(2) ``_pin_sandbox_dns`` — pins the sandbox container's DNS to a tunnel-routed
resolver when ``STRIX_DOCKER_SANDBOX_DNS`` is set (the ``strixvpn`` wrapper sets
it), closing a DNS leak the Mullvad split would otherwise have. See each
function's own docstring.

----------------------------------------------------------------------------
Widen Caido's host-side readiness window (auto-loaded into Strix via PYTHONPATH).

Strix's ``runtime.caido_bootstrap.bootstrap_caido`` connects to the in-sandbox
Caido proxy with ``Client.connect()``, which uses the Caido SDK's default
readiness budget: 5 retries x 5s interval ~= 25s. Caido itself is healthy and
normally reports ready in ~1s, but during the scan-startup storm (Caido's DB
migrations + workspace staging + the first LLM calls all competing for IO and
the event loop) that 25s window is sometimes missed. The failed bootstrap is
then cached for the WHOLE scan, so every proxy tool call fails for hours with
``InstanceNotReadyError`` and the (very useful) intercepting proxy is dead.

No released Strix — nor ``main`` — exposes an env/config knob for this window,
and none of them retries a bootstrap once it has failed. So widen the window
here by wrapping ``Client.ready`` to substitute a larger ``ReadyOptions`` when
Strix passes none. Over the longer wall-clock budget the probe simply keeps
trying until the brief startup contention clears.

This file is kept in the nixos-config repo and auto-imported as ``sitecustomize``
via PYTHONPATH from the ``strix()`` wrapper in ``zsh.nix``, so a
``uv tool upgrade strix-agent`` (which rewrites site-packages) cannot wipe it.
Tune with STRIX_CAIDO_READY_RETRIES / _INTERVAL_MS / _TIMEOUT_MS; set
STRIX_DEBUG=1 to print a one-line confirmation to stderr.
"""

from __future__ import annotations

import os
import sys


def _widen_caido_readiness() -> None:
    try:
        from caido_sdk_client import client as _client
    except Exception:
        # Not a Strix interpreter (the Caido SDK is absent) — no-op, so this is
        # harmless if it ever lands on an unrelated python's PYTHONPATH.
        return

    try:
        retries = int(os.environ.get("STRIX_CAIDO_READY_RETRIES", "40"))
        interval = int(os.environ.get("STRIX_CAIDO_READY_INTERVAL_MS", "3000"))
        timeout = int(os.environ.get("STRIX_CAIDO_READY_TIMEOUT_MS", "8000"))
    except ValueError:
        retries, interval, timeout = 40, 3000, 8000

    # Defensive against a double import (e.g. site + explicit).
    if getattr(_client.Client.ready, "_strix_widened", False):
        return

    _orig_ready = _client.Client.ready

    async def ready(self, options=None):  # noqa: ANN001, ANN201
        if options is None:
            options = _client.ReadyOptions(
                interval=interval, retries=retries, timeout=timeout
            )
        return await _orig_ready(self, options)

    ready._strix_widened = True  # type: ignore[attr-defined]
    _client.Client.ready = ready

    if os.environ.get("STRIX_DEBUG"):
        print(
            f"[strix-caido-readiness] window widened: retries={retries} "
            f"interval={interval}ms timeout={timeout}ms "
            f"(~{retries * interval // 1000}s budget)",
            file=sys.stderr,
        )


def _pin_sandbox_dns() -> None:
    """Pin the sandbox container's DNS servers to tunnel-routed resolvers.

    On a user-defined Docker network (the ``strix-vpn`` net the Mullvad split
    uses), Docker hands the container its embedded resolver, 127.0.0.11. The
    embedded resolver forwards upstream queries from the HOST network namespace,
    so they egress on the laptop's real connection — bypassing the strix-vpn
    policy route and the ``:53 -> 10.64.0.1`` DNAT. The result: every target
    hostname the agent resolves leaks to the host/ISP resolver, even though all
    TCP egress is correctly tunneled (your ISP sees the targets; their
    authoritative DNS sees a resolver inconsistent with the Mullvad exit).

    Giving the container an explicit ``--dns`` flips this: the embedded resolver
    then forwards from the CONTAINER subnet, which the strix-vpn DNAT catches and
    sends through the tunnel to the Mullvad resolver (verified: resolver egress
    becomes the Mullvad exit). Strix exposes no knob for container DNS, so inject
    it into the sandbox ``create_kwargs`` here, gated on STRIX_DOCKER_SANDBOX_DNS
    (comma-separated; the ``strixvpn`` wrapper sets ``10.64.0.1``). Unset => this
    is a no-op, so plain ``strix`` runs and the redteam VM are untouched. Pinning
    10.64.0.1 (the in-tunnel resolver) is correct with OR without the DNAT, since
    from the sandbox subnet it routes straight into the tunnel either way.
    """
    servers = [
        s.strip()
        for s in os.environ.get("STRIX_DOCKER_SANDBOX_DNS", "").split(",")
        if s.strip()
    ]
    if not servers:
        return
    try:
        from strix.runtime import docker_client as _dc
    except Exception:
        # Not a Strix interpreter, or the internal moved — no-op. The strixvpn
        # preflight fails CLOSED on a DNS leak, so a silently-missed patch blocks
        # the launch rather than leaking.
        return

    orig = getattr(_dc, "_apply_sandbox_network", None)
    if orig is None or getattr(orig, "_strix_dns_pinned", False):
        return

    def _apply_sandbox_network(create_kwargs):  # noqa: ANN001, ANN202
        orig(create_kwargs)
        # Pin DNS only when the sandbox is actually being placed on the VPN
        # network (the same condition under which orig set "network").
        if create_kwargs.get("network"):
            create_kwargs["dns"] = list(servers)

    _apply_sandbox_network._strix_dns_pinned = True  # type: ignore[attr-defined]
    _dc._apply_sandbox_network = _apply_sandbox_network

    if os.environ.get("STRIX_DEBUG"):
        print(
            f"[strix-sandbox-dns] sandbox --dns pinned to {','.join(servers)}",
            file=sys.stderr,
        )


_widen_caido_readiness()
_pin_sandbox_dns()
