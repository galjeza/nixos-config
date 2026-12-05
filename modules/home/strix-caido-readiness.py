"""Strix sitecustomize: Caido readiness patch, auto-loaded into Strix via PYTHONPATH.

This file is imported as ``sitecustomize`` and carries one patch,
``_widen_caido_readiness``, a no-op unless Strix's Caido SDK is present on the
interpreter, so it is harmless if it ever lands on an unrelated python's
PYTHONPATH.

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
via PYTHONPATH from the ``strix()`` wrapper (in ``modules/home/strix.nix`` on the
laptop, and baked into ``modules/system/redteam-vm.nix`` in the VM), so a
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


_widen_caido_readiness()
