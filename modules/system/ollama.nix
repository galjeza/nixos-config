{ config, pkgs, ... }:

# ── Local LLM for opencode ──────────────────────────────────────────────────
# Shared by both hosts. Ollama listens on :11434 and opencode talks to its
# OpenAI-compatible /v1 endpoint (provider blocks in
# modules/llm-clients.nix). `desktop` also serves it to the laptop
# over Tailscale; see hosts/desktop/configuration.nix. Which GPU it runs on,
# and when, is in each host file.
#
# The Vulkan build, not ollama-cuda/-rocm: it is free, so it comes from
# cache.nixos.org instead of a long local build, and the same package drives
# the laptop's NVIDIA card and the desktop's Radeon. Ollama ignores integrated
# GPUs unless OLLAMA_IGPU_ENABLE=1, so without a discrete card it runs on the
# CPU.
#
# ONE set of weights, two names. We pull huihui_ai/Qwen4-abliterated at
# 35b-a3b-UD-Q4_K_M — Qwen4-35B-A3B (a MoE with ~3B active parameters, so usable
# even on 8 GB of VRAM; replaced Qwen3.6-35B-A3B on 2026-12-21) with its refusals
# abliterated by huihui-ai, Unsloth's Q4_K_M quant. It is 36 GB, not ~20: Qwen4
# adds a 20B-parameter n-gram embedding table that is looked up, not computed,
# so it costs RAM but no speed. From it, ollama-create-coding.service builds
# `qwen4-abliterated-coding`, the SAME weights with our sampling and batch
# settings (see the Modelfile in ./ollama/). That derived model is what opencode
# uses; it shares the base's weight blob on disk, so keeping both costs nothing.
# The VRAM/RAM split needs no setting: Ollama leaves -ngl unset, and its bundled
# llama-server's `--fit` (default on) keeps the attention/dense weights and KV
# cache in VRAM and spills MoE expert weights to system RAM until it fits.
# Forcing `LLAMA_ARG_N_CPU_MOE` would override that.
#
# Do NOT set services.ollama.syncModels: it deletes any model not in loadModels,
# which would wipe the derived coding model on every rebuild.
{
  services.ollama = {
    enable = true;
    package = pkgs.ollama-vulkan;
    loadModels = [ "huihui_ai/Qwen4-abliterated:35b-a3b-UD-Q4_K_M" ];
    environmentVariables = {
      # Ollama's default context is too small for opencode, whose system prompt
      # and tool definitions alone use ~10k tokens. Only 10 of the model's 40
      # layers keep a KV cache (the rest are Gated DeltaNet linear attention), so
      # 64k at q8_0 is well under 1 GB of VRAM. The model goes to 1M, but two
      # things capped us at 64k (measured on Qwen3.6, same size and layout):
      # (1) the laptop's 8 GB GPU OOMed on the attention compute buffer once
      # a conversation passed ~90k tokens (vk ErrorOutOfDeviceMemory → opencode
      # "stream ended without finish_reason"); (2) prefill runs at ~170-225
      # tok/s with the experts in RAM, so a full 256k would take ~20-25 min.
      # 64k is plenty for coding and keeps turns usable on both hosts. Must
      # match `limit.context` in modules/llm-clients.nix.
      OLLAMA_CONTEXT_LENGTH = "65536";
      OLLAMA_KV_CACHE_TYPE = "q8_0"; # needs flash attention
      OLLAMA_FLASH_ATTENTION = "1";
      # The default 5 min unloads the model between opencode turns, and the
      # next request then re-prefills the whole conversation from scratch
      # (60-90k tokens = 2-3 min on the desktop). An hour keeps the KV cache
      # warm across a working session but still frees the VRAM for games.
      OLLAMA_KEEP_ALIVE = "1h";
    };
  };

  # Build the coding-tuned model from the pulled base, declaratively, so it
  # survives a from-scratch install instead of being a hand-made `ollama create`
  # that only lives on one disk. Runs after the base is pulled; idempotent, so
  # it re-asserts the model on every boot/rebuild. `ollama create` only writes a
  # small manifest over the shared blob, so it is fast and adds no disk.
  systemd.services.ollama-create-coding = {
    description = "Build the qwen4-abliterated-coding Ollama model from its Modelfile";
    wantedBy = [ "multi-user.target" ];
    after = [
      "ollama.service"
      "ollama-model-loader.service"
    ];
    wants = [ "ollama-model-loader.service" ];
    requires = [ "ollama.service" ];
    # Inherit OLLAMA_MODELS etc. from the daemon, but talk to it on loopback:
    # the desktop sets host 0.0.0.0, which is not a valid connect address.
    environment = config.systemd.services.ollama.environment // {
      OLLAMA_HOST = "127.0.0.1:11434";
    };
    serviceConfig = {
      Type = "oneshot";
      User = "ollama";
      Group = "ollama";
      RemainAfterExit = true;
    };
    script = ''
      for _ in $(seq 120); do
        ${pkgs.curl}/bin/curl -sf http://127.0.0.1:11434/api/version >/dev/null && break
        sleep 1
      done
      exec ${config.services.ollama.package}/bin/ollama create qwen4-abliterated-coding \
        -f ${./ollama/qwen4-abliterated-coding.Modelfile}
    '';
  };
}
