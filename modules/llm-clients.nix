# Config for the coding agents that talk to our Ollama — opencode and Qwen Code —
# the ONE source for every machine that runs them. A function of where each
# Ollama is reachable from, because that differs:
#   laptop/desktop (modules/home/llm-clients.nix): local = 127.0.0.1, desktop =
#     the desktop's Tailscale name;
#   redteam VM (modules/system/redteam-vm.nix): both are QEMU guestfwd addresses
#     that the HOST proxies, so neither request uses the VM's Mullvad tunnel.
# The model and its context must match modules/system/ollama.nix
# (OLLAMA_CONTEXT_LENGTH).
#
# Returns:
#   opencodeConfig — attrset for ~/.config/opencode/opencode.json. Built-in
#     providers (opencode-go, zai-coding-plan) need no entry, only their key.
#   qwen-code — the qwen-code package, wrapped so it reads our settings as its
#     SYSTEM DEFAULTS layer (QWEN_CODE_SYSTEM_DEFAULTS_PATH, the lowest-precedence
#     settings file). ~/.qwen/settings.json stays a normal writable file, which
#     it must: `/model` and `/auth` write the current choice back to it.
{
  pkgs,
  localURL,
  desktopURL,
}:
let
  model = "qwen3.6-abliterated-coding:latest";
  context = 65536; # must match OLLAMA_CONTEXT_LENGTH in system/ollama.nix (see why there)
  # Max completion tokens per reply (opencode's limit.output + Qwen Code's
  # samplingParams.max_tokens). Raised 16384 -> 32768 because single replies that
  # write large content hit the cap ("Response truncated due to token limits" in
  # Qwen Code, which does not auto-continue). Trade-off: output is part of the
  # `context` budget above, so this leaves ~32k for prompt/history (opencode
  # compacts sooner), and a runaway reply now takes ~2x as long before it is cut.
  output = 32768;

  machines = {
    local = localURL;
    desktop = desktopURL;
  };

  opencodeModel = where: {
    ${model} = {
      name = "Qwen3.6 Abliterated Coding (${where})";
      tools = true;
      limit = { inherit context output; };
    };
  };

  # Qwen Code tells two same-id models apart by baseUrl, so both machines can
  # offer the same model in its `/model` picker. The first entry (local) is the
  # startup default.
  qwenSettings = {
    security.auth.selectedType = "openai";
    model.name = model;
    modelProviders.openai =
      map
        (where: {
          id = model;
          name = "Qwen3.6 Abliterated Coding (${where})";
          envKey = "OLLAMA_API_KEY";
          baseUrl = "${machines.${where}}/v1";
          generationConfig = {
            contextWindowSize = context;
            # Sampling comes from the Modelfile (modules/system/ollama/); only cap
            # the reply length, like opencode's `limit.output`.
            samplingParams.max_tokens = output;
            # Prefill with the experts in RAM is slow (~200 tok/s on the laptop),
            # so a long conversation can take minutes before the first token.
            # The default 4-min idle guard would abort it.
            timeout = 900000;
            streamIdleTimeoutMs = 900000;
          };
        })
        [
          "local"
          "desktop"
        ];
  };
in
{
  opencodeConfig = {
    "$schema" = "https://opencode.ai/config.json";
    provider = {
      ollama = {
        npm = "@ai-sdk/openai-compatible";
        name = "Ollama (local)";
        options.baseURL = "${localURL}/v1";
        models = opencodeModel "local";
      };
      ollama-desktop = {
        npm = "@ai-sdk/openai-compatible";
        name = "Ollama (desktop)";
        options.baseURL = "${desktopURL}/v1";
        models = opencodeModel "desktop";
      };
    };
  };

  qwen-code = pkgs.symlinkJoin {
    name = "qwen-code-${pkgs.qwen-code.version}";
    paths = [ pkgs.qwen-code ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    # Ollama needs no key, but an OpenAI-compatible route must have one to send.
    postBuild = ''
      wrapProgram $out/bin/qwen \
        --set QWEN_CODE_SYSTEM_DEFAULTS_PATH ${pkgs.writeText "qwen-code-defaults.json" (builtins.toJSON qwenSettings)} \
        --set-default OLLAMA_API_KEY ollama
    '';
    inherit (pkgs.qwen-code) meta;
  };
}
