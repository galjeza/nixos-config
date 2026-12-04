{ pkgs, ... }:

# ── Local LLM for opencode ──────────────────────────────────────────────────
# Shared by both hosts. Ollama listens on :11434 and opencode talks to its
# OpenAI-compatible /v1 endpoint (provider blocks in
# ~/.config/opencode/opencode.jsonc). `desktop` also serves it to the laptop
# over Tailscale; see hosts/desktop/configuration.nix. Which GPU it runs on,
# and when, is in each host file.
#
# The Vulkan build, not ollama-cuda/-rocm: it is free, so it comes from
# cache.nixos.org instead of a long local build, and the same package drives
# the laptop's NVIDIA card and the desktop's Radeon. Ollama ignores integrated
# GPUs unless OLLAMA_IGPU_ENABLE=1, so without a discrete card it runs on the
# CPU.
#
# qwen3.6:35b-a3b-coding is a MoE with ~3B active parameters, so it is usable
# even with 8 GB of VRAM. The VRAM/RAM split needs no setting: Ollama leaves
# -ngl unset, and its bundled llama-server's `--fit` (default on) keeps the
# attention/dense weights and KV cache in VRAM and spills MoE expert weights to
# system RAM until it fits. Forcing `LLAMA_ARG_N_CPU_MOE` would override that.
# It is tagged for tool calling, which opencode's agent loop needs.
#
# huihui_ai/Qwen3.6-abliterated:35b-a3b is the same base model with its
# refusals abliterated (the general model, not the -coding tune), so the same
# VRAM/RAM split and context settings below apply to it unchanged.
{
  services.ollama = {
    enable = true;
    package = pkgs.ollama-vulkan;
    loadModels = [
      "qwen3.6:35b-a3b-coding"
      "huihui_ai/Qwen3.6-abliterated:35b-a3b"
    ];
    environmentVariables = {
      # Ollama's default context is too small for opencode, whose system prompt
      # and tool definitions alone use ~10k tokens. Only 10 of the model's 42
      # layers keep a KV cache (the rest are linear-attention), so 128k at q8_0
      # is ~1.3 GB of VRAM (32k at f16 was 0.64 GB). The model goes to 256k,
      # but prefill on the laptop runs at ~170-225 tok/s with the experts in
      # RAM, so re-reading a full 256k context would take ~20-25 min. Must match
      # `limit.context` in ~/.config/opencode/opencode.jsonc.
      OLLAMA_CONTEXT_LENGTH = "131072";
      OLLAMA_KV_CACHE_TYPE = "q8_0"; # needs flash attention
      OLLAMA_FLASH_ATTENTION = "1";
    };
  };
}
