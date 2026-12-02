{ pkgs, ... }:
{
  # Rust toolchain + tooling.
  #
  # This is the plain nixpkgs toolchain rather than rustup: it tracks whatever
  # `nixos-unstable` ships and moves with the flake, so there is no second
  # version manager to keep in sync. `~/.cargo/bin` is already on PATH (see
  # `envExtra` in 'zsh.nix'), so `cargo install`ed binaries still work. If a
  # project ever needs a pinned or nightly toolchain, use a per-project
  # `nix develop` shell (e.g. via `rust-overlay`) instead of layering rustup
  # on top of this. The same goes for crates that link system libraries
  # (`openssl-sys` and friends): a bare `pkg-config` in `home.packages` finds
  # nothing, the `.pc` files only exist inside a nix shell that has the library.
  #
  # `rust-analyzer` here is the nixpkgs *wrapper*, which exports RUST_SRC_PATH
  # pointing at `rustPlatform.rustLibSrc` — so "go to definition" into `Vec` or
  # `Option` resolves to real std sources with no extra env wiring. It is
  # enabled as the `rust_analyzer` LSP in 'nvim/plugin/40_plugins.lua' and
  # configured in 'nvim/after/lsp/rust_analyzer.lua'.
  home.packages = with pkgs; [
    rustc
    cargo
    clippy # `cargo clippy` — also what rust-analyzer runs on save
    rustfmt # `cargo fmt` — also conform's `rust` formatter
    rust-analyzer

    # Cargo helpers
    cargo-nextest # `cargo nextest run` — faster test runner, better output
    bacon # background `cargo check`/clippy/test TUI, reruns on file change

    # `Cargo.toml` language server + formatter (enabled in nvim as `taplo`)
    taplo

    # Rust exercises. `rustlings init` writes them (and a `Cargo.toml`, so
    # rust-analyzer works) into ./rustlings; progress lives in that folder.
    rustlings
  ];
}
