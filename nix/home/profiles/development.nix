{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  inherit (pkgs.stdenv.hostPlatform) isLinux;
  inherit (config.dotfiles) flakeOptions;
  isGenericLinux = config.targets.genericLinux.enable or false;
  isNixOS = isLinux && !isGenericLinux;
  cfg = config.dotfiles.profiles;

  # nixpkgs gained herdr just after this flake.lock pin, and herdr's own flake
  # builds it from source (Rust + Zig) with no cache behind it. herdr-nix wraps
  # the upstream release binaries, keeping this a hash-verified download.
  herdr = inputs.herdr-nix.packages.${pkgs.stdenv.hostPlatform.system}.default;

in
{
  options.dotfiles.profiles.development.enable = lib.mkEnableOption "development packages";

  config = lib.mkIf cfg.development.enable {
    home.packages =
      with pkgs;
      [
        devenv
        git-absorb
        github-cli
        ast-grep
        shellcheck
        tokei
        universal-ctags
        herdr
        herdr-desktop
        prettier
        # Run semgrep via `uvx semgrep`. Its tightly pinned Python deps clash
        # with nixpkgs' shared package set and break it on routine updates.
        uv
      ]
      ++ lib.optionals isLinux [ distrobox ]
      ++ lib.optionals isNixOS [ man-pages ]
      ++ lib.optionals cfg.extras.enable [ nixos-shell ];

    dotfiles.agents = {
      claude.enable = lib.mkDefault true;
      codex.enable = lib.mkDefault true;
      antigravity.enable = lib.mkDefault true;
      pstack.enable = lib.mkDefault true;
      skills.enable = lib.mkDefault true;
    };

    programs.direnv = {
      enable = lib.mkDefault true;
      nix-direnv.enable = lib.mkDefault true;
    };

    programs.jujutsu = {
      enable = lib.mkDefault true;
      settings = {
        user = {
          name = flakeOptions.user.fullName;
          email = flakeOptions.user.email;
        };
      };
    };

    dotfiles.gitsign = {
      enable = lib.mkDefault true;
      enableCredentialCache = lib.mkDefault true;
      settings.connectorID = lib.mkDefault "https://github.com/login/oauth";
    };
  };
}
