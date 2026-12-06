{
  config,
  lib,
  pkgs,
  ...
}:

{
  options.dotfiles.profiles.apps = {
    enable = lib.mkEnableOption "essential apps for Macs";

    t3code.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to install T3 Code from its Homebrew cask.";
    };
  };

  config = lib.mkIf config.dotfiles.profiles.apps.enable {
    # Manage Homebrew with nix-darwin. Mainly useful for managing casks and
    # App Store installations. Any formula or cask not specified in the config
    # would be automatically uninstalled by default.
    homebrew = {
      enable = lib.mkDefault true;
      onActivation = {
        autoUpdate = lib.mkDefault true;
        upgrade = lib.mkDefault true;
        cleanup = lib.mkDefault "uninstall";
      };
    };

    homebrew.casks = [
      "aquaskk"
      "firefox"
      "gimp"
      "inkscape"
      "iterm2"
      "krita"
      "netnewswire"
      "t3-code"
      "tinycast"
      "wireshark-app"
      "zotero"
    ]
    ++ lib.optional config.dotfiles.profiles.apps.t3code.enable "t3-code";

    homebrew.masApps = {
      "uBlock Origin Lite" = 6745342698;
    };

    environment.systemPackages = [ pkgs.mas ];
  };
}
