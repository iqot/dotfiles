{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
  cfg = config.dotfiles.profiles.t3code;
  agents = config.dotfiles.agents;
  json = pkgs.formats.json { };

  # Every agent is pinned to an exact Nix binary so T3 Code never resolves it
  # through PATH, where a self-updating install could shadow the Nix build.
  # The binaries come from dotfiles.agents, so T3 Code runs the same wrapped
  # agents as the shell, even ones a machine keeps off its PATH. Every leaf is
  # a default, so machines can override any field without lib.mkForce.
  # T3 Code rejects settings.json when an instance lacks `driver`.
  provider = driver: displayName: binaryPath: {
    driver = lib.mkDefault driver;
    displayName = lib.mkDefault displayName;
    enabled = lib.mkDefault true;
    config.binaryPath = lib.mkDefault binaryPath;
  };

  exe =
    agent: program: if agent.finalPackage == null then null else "${agent.finalPackage}/bin/${program}";

  catalog = {
    claude = {
      instance = "claudeAgent";
      agent = agents.claude;
      settings = provider "claudeAgent" "Claude" (exe agents.claude "claude");
    };
    # T3 Code drives Antigravity through the agy CLI's ACP mode. Since 0.1.11
    # it refuses Google's separate ACP server (agy_acp_server.par), and it
    # only accepts an executable named `agy` or `antigravity`.
    antigravity = {
      instance = "antigravity";
      agent = agents.antigravity;
      settings = provider "antigravity" "Antigravity" (exe agents.antigravity "agy");
    };
    codex = {
      instance = "codex";
      agent = agents.codex;
      settings = provider "codex" "Codex" (exe agents.codex "codex");
    };
  };

  # Points the telemetry endpoints nowhere, for T3 Code and the agents it
  # spawns alike.
  privacyEnv = {
    DO_NOT_TRACK = "1";
    OTEL_SDK_DISABLED = "true";
    T3CODE_TELEMETRY_ENABLED = "false";
    T3CODE_OTEL_SDK_DISABLED = "true";
    T3CODE_POSTHOG_HOST = "http://127.0.0.1:9";
  };

  policyPath =
    if isDarwin then "/Library/Application Support/T3Code/policy.json" else "/etc/t3code/policy.json";

  policyRaw = json.generate "t3code-policy-unchecked.json" (
    {
      schemaVersion = 1;
      organization = "Local Hardening Policy";
    }
    // cfg.managedPolicy
  );

  # With no Nix-built T3 Code (macOS uses the Homebrew cask) there's no `t3`
  # to check the policy with, so it's installed as written.
  policyFile =
    if config.programs.t3code.package == null then
      policyRaw
    else
      pkgs.runCommand "t3code-policy.json" { } ''
        HOME=$TMPDIR ${lib.getExe' config.programs.t3code.package "t3"} policy check ${policyRaw}
        cp ${policyRaw} $out
      '';

  # The policy lives in a root-owned system path, which Home Manager can't
  # write. BSD install has no -D, hence the separate install -d, which also
  # resets the owner and mode of a directory that already exists.
  installPolicy = pkgs.writeShellApplication {
    name = "t3code-install-policy";
    text = ''
      dir=${lib.escapeShellArg (builtins.dirOf policyPath)}
      target=${lib.escapeShellArg policyPath}
      if [[ -L $dir || -L $target ]]; then
        echo "Refusing to install through a symbolic link: $target" >&2
        exit 1
      fi
      sudo install -d -m 0755 -o root -g 0 "$dir"
      sudo install -m 0644 -o root -g 0 ${policyFile} "$target"
      echo "Installed $target. Restart T3 Code to load it."
    '';
  };
in
{
  options.dotfiles.profiles.t3code = {
    enable = lib.mkEnableOption "T3 Code";

    providers = lib.mkOption {
      type = with lib.types; listOf (enum (lib.attrNames catalog));
      default = [ ];
      example = [
        "claude"
        "antigravity"
      ];
      description = ''
        Agents to register with T3 Code, using the binaries from
        {option}`dotfiles.agents`. Anything outside this catalog, such as
        company-specific endpoints, belongs in the machine's own
        {option}`programs.t3code.userSettings.providerInstances`.
      '';
    };

    mode = lib.mkOption {
      type = lib.types.enum [
        "desktop"
        "server"
      ];
      default = "desktop";
      description = ''
        `desktop` installs the app. `server` runs headless {command}`t3 serve`
        as a user service.
      '';
    };

    server = {
      host = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        # Loopback by default. WSL forwards it to Windows' localhost, and
        # anything wider (e.g. --tailscale-serve) is opted into per machine.
        default = "127.0.0.1";
        description = "Address passed to `t3 serve --host`. Null omits the flag.";
      };

      port = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
        description = "Port passed to `t3 serve --port`. Null keeps T3 Code's default.";
      };
    };

    telemetry = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Whether T3 Code may send telemetry. When false, telemetry is switched
        off through environment variables in the session and the server. The
        session variables include the generic `DO_NOT_TRACK` and
        `OTEL_SDK_DISABLED`, so they reach every program started from a shell.
        Apps launched from the macOS Dock or Finder don't read them; set
        `managedPolicy.limits.telemetry = false` to cover those.
      '';
    };

    managedPolicy = lib.mkOption {
      type = lib.types.nullOr (lib.types.attrsOf json.type);
      default = null;
      example = {
        limits = {
          telemetry = false;
          webhookTasks = false;
        };
      };
      description = ''
        A T3 Code managed policy. `schemaVersion` and `organization` are
        filled in. The policy lives at a root-owned system path, so run
        {command}`t3code-install-policy` after changing it; activation warns
        while the installed copy is out of date.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions =
          map (name: {
            assertion = catalog.${name}.agent.finalPackage != null;
            message = "dotfiles.profiles.t3code: the ${name} provider needs dotfiles.agents.${name}.package, which is null.";
          }) cfg.providers
          ++ [
            {
              assertion = !(isDarwin && cfg.mode == "server");
              message = "dotfiles.profiles.t3code: server mode isn't supported on macOS, where the app comes from the t3-code Homebrew cask.";
            }
          ];

        programs.t3code = {
          enable = true;
          # On macOS the app comes from the t3-code Homebrew cask, so Nix
          # only manages its settings.
          package = lib.mkIf isDarwin (lib.mkDefault null);
          server = lib.mkIf (cfg.mode == "server") {
            enable = true;
            extraArgs =
              lib.optionals (cfg.server.host != null) [
                "--host"
                cfg.server.host
              ]
              ++ lib.optionals (cfg.server.port != null) [
                "--port"
                (toString cfg.server.port)
              ];
          };

          # Match herdr-app, which uses Fira Code for both its terminal and UI.
          clientSettings = {
            fontFamilySans = lib.mkDefault "Fira Code";
            fontFamilyCode = lib.mkDefault "Fira Code";
            fontFamilyComposer = lib.mkDefault "Fira Code";
            fontFamilyTerminal = lib.mkDefault "Fira Code";
          };

          userSettings.providerInstances = lib.mkMerge (
            map (name: { ${catalog.${name}.instance} = catalog.${name}.settings; }) cfg.providers
          );
        };
      }

      (lib.mkIf (!cfg.telemetry) {
        home.sessionVariables = lib.mapAttrs (_: lib.mkDefault) privacyEnv;
      })

      # mkBefore lets a machine's own Environment entries win, since systemd
      # keeps the last value set.
      (lib.mkIf (!cfg.telemetry && cfg.mode == "server") {
        systemd.user.services.t3code.Service.Environment = lib.mkBefore (
          lib.mapAttrsToList (name: value: "${name}=${value}") privacyEnv
        );
      })

      (lib.mkIf (cfg.managedPolicy != null) {
        home.packages = [ installPolicy ];
        home.activation.checkT3codePolicy = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if ! cmp -s ${policyFile} ${lib.escapeShellArg policyPath}; then
            warnEcho "The T3 Code policy at ${policyPath} is missing or out of date. Run t3code-install-policy."
          fi
        '';
      })
    ]
  );
}
