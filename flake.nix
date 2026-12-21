{
  description = "NixOS configuration";

  # inputs are external dependencies - like package.json in Node.js
  inputs = {
    # main package repository (rolling)
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    home-manager = {
      # rolling home-manager to match nixpkgs
      url = "github:nix-community/home-manager";
      # tell home-manager to use the same nixpkgs as above
      # instead of downloading its own copy
      inputs.nixpkgs.follows = "nixpkgs";
    };

    neovim-nightly-overlay.url = "github:nix-community/neovim-nightly-overlay";

    # Hermes Agent (Nous Research) — the `hermes` CLI and the Hermes Desktop
    # Electron app, from upstream's own flake + home-manager module (see
    # modules/home/hermes.nix). nixpkgs is deliberately NOT followed: the
    # flake pins fixed-output hashes (pnpm deps) against its own nixpkgs.
    hermes-agent.url = "github:NousResearch/hermes-agent";
  };

  # outputs is what this flake produces - one NixOS system per host, plus the
  # `nix fmt` formatter
  outputs =
    {
      nixpkgs,
      home-manager,
      neovim-nightly-overlay,
      hermes-agent,
      ...
    }:
    let
      system = "x86_64-linux";

      # shared home-manager config used by all machines
      homeManagerModule.home-manager = {
        useGlobalPkgs = true;
        useUserPackages = true;
        users.galjeza = import ./modules/home/default.nix;
        backupFileExtension = "bak";
        sharedModules = [ hermes-agent.homeManagerModules.default ];
      };

      neovimNightlyModule = {
        nixpkgs.overlays = [ neovim-nightly-overlay.overlays.default ];
      };

      # Every host is the same recipe: its own 'hosts/<name>/configuration.nix'
      # (which pulls in that host's hardware config + modules/system/common.nix)
      # plus the shared neovim overlay and home-manager modules.
      # `networking.hostName` is set inside each host file and MUST equal the
      # attr name here — the `rebuild` aliases rely on nixos-rebuild resolving
      # nixosConfigurations.<hostname> itself.
      mkHost =
        name:
        nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            ./hosts/${name}/configuration.nix
            neovimNightlyModule
            home-manager.nixosModules.home-manager
            homeManagerModule
          ];
        };

      hosts = [
        "lenovo-yoga"
        "desktop"
      ];
    in
    {
      nixosConfigurations = (nixpkgs.lib.genAttrs hosts mkHost) // {
        # Disposable, egress-locked attack VM (adversary-emulation opsec).
        # Separate recipe ON PURPOSE: it must NOT pull in the desktop
        # common.nix or home-manager — it's a minimal, neutral, throwaway box.
        #   nixos-rebuild build-vm --flake ~/nixos-config#redteam-vm
        #   ./result/bin/run-ops-vm
        # See modules/system/redteam-vm.nix for the host-side prerequisites.
        redteam-vm = nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            ./modules/system/redteam-vm.nix
            # Same nightly neovim the hosts run — the shared nvim/ config needs
            # 0.13 (vim.pack); stable nixpkgs neovim would break it. This adds
            # ONLY the overlay, not common.nix/home-manager, so the box stays
            # minimal. Build happens on the host, so it reuses the cached nightly.
            neovimNightlyModule
          ];
        };
      };

      # `nix fmt` formats the whole tree. nixfmt-tree is the treefmt wrapper
      # around nixfmt (the RFC-166 formatter, formerly `nixfmt-rfc-style`) —
      # `nix fmt` hands its formatter a directory, which bare nixfmt has
      # deprecated, and the wrapper is what handles that properly.
      formatter.${system} = nixpkgs.legacyPackages.${system}.nixfmt-tree;
    };
}
