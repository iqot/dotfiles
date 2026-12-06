{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  cfg = config.dotfiles.agents;
  json = pkgs.formats.json { };

  # Wraps an agent with extra makeWrapper flags. Node goes onto the agent's
  # own PATH rather than the interactive one, which is enough for everything
  # an agent spawns itself: npx-based MCP servers, skill helper scripts, and
  # the like. With no flags, the package passes through unwrapped.
  wrapAgent =
    {
      package,
      program,
      withNode,
      extraWrapperArgs,
    }:
    let
      wrapperArgs =
        lib.optionals withNode [
          "--prefix"
          "PATH"
          ":"
          (lib.makeBinPath [ cfg.nodePackage ])
        ]
        ++ extraWrapperArgs;
    in
    if package == null then
      null
    else if wrapperArgs == [ ] then
      package
    else
      pkgs.symlinkJoin {
        name = "${package.name}-wrapped";
        paths = [ package ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          wrapProgram $out/bin/${program} ${lib.escapeShellArgs wrapperArgs}
        '';
        inherit (package) meta;
      };

  addFlag = flag: [
    "--add-flag"
    flag
  ];

  claudeSettings = json.generate "claude-settings.json" cfg.claude.settings;

  # One --add-flag per argument keeps paths with spaces intact.
  claudeFlags =
    lib.concatMap (dir: addFlag "--plugin-dir" ++ addFlag "${dir}") cfg.claude.pluginDirs
    ++ lib.optionals (cfg.claude.settings != { }) (addFlag "--settings" ++ addFlag "${claudeSettings}");

  # Agents only discover skills one level deep, so each upstream category
  # becomes its own source with maxDepth 1. Recursing instead would yield
  # nested IDs like "engineering/tdd", which land at a path no agent reads.
  mattpocockSkills = category: {
    path = inputs.mattpocock-skills;
    subdir = "skills/${category}";
    filter.maxDepth = 1;
  };

  # Claude Code gets pstack as a plugin. Other agents get its skills renamed
  # to pstack-*, so they can't collide with same-named skills such as tdd.
  # Links between sibling skills (../poteto-mode/...) are renamed to match.
  #
  # The renaming happens in a derivation linked in with home.file, not in an
  # agent-skills transform. A transform reads SKILL.md at evaluation time,
  # which is import-from-derivation and stops evaluating one platform's
  # configuration on another.
  pstackSkillsSrc = "${inputs.pstack-claude}/plugins/pstack/skills";
  pstackSkillNames = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir pstackSkillsSrc)
  );
  pstackSkills = pkgs.runCommand "pstack-skills" { } ''
    mkdir $out
    for name in ${lib.escapeShellArgs pstackSkillNames}; do
      cp -r ${pstackSkillsSrc}/"$name" $out/pstack-"$name"
      chmod -R u+w $out/pstack-"$name"
      sed -i "0,/^name: $name\$/s//name: pstack-$name/" $out/pstack-"$name"/SKILL.md
    done
    find $out -type f -name '*.md' -exec sed -i -E ${
      lib.escapeShellArg (
        lib.concatMapStrings (name: "s#\\.\\./${name}/#../pstack-${name}/#g;") pstackSkillNames
      )
    } {} +
  '';

  agentOptions =
    {
      name,
      package,
      withNode,
    }:
    {
      enable = lib.mkEnableOption name;

      package = lib.mkOption {
        type = lib.types.nullOr lib.types.package;
        default = package;
        description = "The ${name} package. Null leaves it unmanaged.";
      };

      withNode = lib.mkOption {
        type = lib.types.bool;
        default = withNode;
        description = "Whether to put {option}`dotfiles.agents.nodePackage` on the agent's PATH.";
      };

      extraWrapperArgs = lib.mkOption {
        type = with lib.types; listOf str;
        default = [ ];
        example = [
          "--set"
          "DISABLE_AUTOUPDATER"
          "1"
        ];
        description = "Extra {command}`makeWrapper` arguments for the agent's executable.";
      };

      finalPackage = lib.mkOption {
        type = lib.types.nullOr lib.types.package;
        readOnly = true;
        description = ''
          The wrapped ${name} package, or null when {option}`package` is null.
          It's built even when the agent is disabled, so T3 Code can still
          drive an agent that isn't on the interactive PATH.
        '';
      };
    };
in
{
  options.dotfiles.agents = {
    nodePackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.nodejs_22;
      defaultText = lib.literalExpression "pkgs.nodejs_22";
      description = "Node.js put on the PATH of agents with `withNode` set. It stays off the interactive PATH.";
    };

    pstack.enable = lib.mkEnableOption "pstack: the Claude Code plugin, and pstack-* skills for other agents";

    claude =
      agentOptions {
        name = "Claude Code";
        package = pkgs.claude-code;
        withNode = true;
      }
      // {
        pluginDirs = lib.mkOption {
          type = with lib.types; listOf (either path str);
          default = [ ];
          description = "Plugin directories passed to every {command}`claude` run with `--plugin-dir`.";
        };

        settings = lib.mkOption {
          inherit (json) type;
          default = { };
          description = ''
            Claude Code settings passed with `--settings`, layered over
            {file}`~/.claude/settings.json`, which Claude Code keeps writable.
          '';
        };
      };

    codex = agentOptions {
      name = "Codex CLI";
      package = pkgs.codex;
      withNode = true;
    };

    antigravity = agentOptions {
      name = "Antigravity CLI (agy)";
      package = pkgs.antigravity-cli;
      withNode = false;
    };

    skills = {
      enable = lib.mkEnableOption "managed agent skills";

      bundles = {
        vercel.enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to install Vercel's skills.";
        };

        mattpocock.enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to install Matt Pocock's skills.";
        };

        pstack.enable = lib.mkOption {
          type = lib.types.bool;
          default = cfg.pstack.enable;
          defaultText = lib.literalExpression "config.dotfiles.agents.pstack.enable";
          description = "Whether to give agents other than Claude Code the pstack skills, prefixed with `pstack-`.";
        };

        pstack.targets = lib.mkOption {
          type = with lib.types; listOf str;
          default = [
            "codex"
            "antigravity"
          ];
          description = ''
            {option}`programs.agent-skills.targets` that get the pstack-* skills,
            at their `dest`. A disabled target is skipped. Claude Code is left
            out because it loads pstack as a plugin.
          '';
        };
      };
    };
  };

  config = lib.mkMerge [
    {
      dotfiles.agents = {
        claude = {
          pluginDirs = lib.mkIf cfg.pstack.enable [ "${inputs.pstack-claude}/plugins/pstack" ];
          finalPackage = wrapAgent {
            inherit (cfg.claude) package withNode;
            program = "claude";
            extraWrapperArgs = claudeFlags ++ cfg.claude.extraWrapperArgs;
          };
        };
        codex.finalPackage = wrapAgent {
          inherit (cfg.codex) package withNode extraWrapperArgs;
          program = "codex";
        };
        antigravity.finalPackage = wrapAgent {
          inherit (cfg.antigravity) package withNode extraWrapperArgs;
          program = "agy";
        };
      };

      home.packages =
        lib.optional (cfg.claude.enable && cfg.claude.finalPackage != null) cfg.claude.finalPackage
        ++ lib.optional (cfg.codex.enable && cfg.codex.finalPackage != null) cfg.codex.finalPackage
        ++ lib.optional (
          cfg.antigravity.enable && cfg.antigravity.finalPackage != null
        ) cfg.antigravity.finalPackage;
    }

    (lib.mkIf cfg.skills.enable {
      programs.agent-skills = {
        enable = lib.mkDefault true;

        sources =
          lib.optionalAttrs cfg.skills.bundles.vercel.enable {
            vercel = {
              path = inputs.vercel-skills;
              subdir = "skills";
              filter.maxDepth = 1;
            };
          }
          // lib.optionalAttrs cfg.skills.bundles.mattpocock.enable {
            engineering = mattpocockSkills "engineering";
            productivity = mattpocockSkills "productivity";
            misc = mattpocockSkills "misc";
          };

        # Plain definitions rather than mkDefault, so a machine's own
        # enableAll appends to these instead of replacing them.
        skills.enableAll =
          lib.mkIf (cfg.skills.bundles.vercel.enable || cfg.skills.bundles.mattpocock.enable)
            (
              lib.optional cfg.skills.bundles.vercel.enable "vercel"
              ++ lib.optionals cfg.skills.bundles.mattpocock.enable [
                "engineering"
                "productivity"
                "misc"
              ]
            );

        targets = {
          # "link" keeps the skills as home.file symlinks. The default
          # "symlink-tree" would rsync --delete the destination on every
          # activation, taking any plugin or claude.ai-synced skill with it.
          #
          # dest is a literal path rather than the upstream default of
          # "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills". A dest holding shell
          # variables is only resolved at activation time, where session
          # variables are not exported, so it cannot be trusted to expand to
          # the right directory.
          claude = {
            enable = lib.mkDefault cfg.claude.enable;
            structure = lib.mkDefault "link";
            dest = lib.mkDefault ".claude/skills";
          };
          # Codex keeps its bundled skills in ~/.codex/skills/.system, which
          # "symlink-tree" would delete for the same reason.
          codex = {
            enable = lib.mkDefault cfg.codex.enable;
            structure = lib.mkDefault "link";
            dest = lib.mkDefault ".codex/skills";
          };
          # The agy CLI reads global skills from ~/.gemini/config/skills.
          antigravity = {
            enable = lib.mkDefault cfg.antigravity.enable;
            structure = lib.mkDefault "link";
            dest = lib.mkDefault ".gemini/config/skills";
          };
        };
      };
    })

    (lib.mkIf (cfg.skills.enable && cfg.skills.bundles.pstack.enable) {
      home.file = lib.mkMerge (
        map (
          target:
          let
            t = config.programs.agent-skills.targets.${target};
          in
          lib.mkIf t.enable (
            lib.genAttrs' pstackSkillNames (
              name: lib.nameValuePair "${t.dest}/pstack-${name}" { source = "${pstackSkills}/pstack-${name}"; }
            )
          )
        ) cfg.skills.bundles.pstack.targets
      );
    })
  ];
}
