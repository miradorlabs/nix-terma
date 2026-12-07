{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  cfg = config.programs.terma;
  configs = import ../../lib/configs.nix { inherit lib; };
  termaSources = builtins.fromJSON (builtins.readFile ../../sources.json);
  hostSystem = pkgs.stdenv.hostPlatform.system;
  canRun = pkgs.stdenv.buildPlatform.canExecute pkgs.stdenv.hostPlatform;

  generatorPkg =
    if cfg.package != null && canRun then
      cfg.package
    else
      pkgs.buildPackages.callPackage ../../pkgs/terma.nix { };

  dropIns = pkgs.buildPackages.callPackage ../../lib/drop-ins.nix { } {
    terma = generatorPkg;
    inherit (cfg) termaPath relayAddr;
  };

  dropIn = target: {
    source = "${dropIns}/${target}";
    force = true;
  };

  hasClaudeModule = options.programs ? claude-code;
  hasCodexHooks = options.programs ? codex && options.programs.codex ? hooks;
  claudeUpstream = hasClaudeModule && config.programs.claude-code.enable;
  codexUpstream = hasCodexHooks && config.programs.codex.enable;

  claudeSettings = configs.mkClaudeSettings { inherit (cfg) termaPath relayAddr; };
  codexHooks = configs.mkCodexHooks { inherit (cfg) termaPath; };
  antigravityHooks = configs.mkAntigravityHooks { inherit (cfg) termaPath; };
  museSettings = configs.mkMuseSettings { inherit (cfg) termaPath; };

  jsonFile = name: value: (pkgs.formats.json { }).generate name value;

  shellNames = [
    "zsh"
    "bash"
    "fish"
  ];
  copilotShells =
    if cfg.agents.copilot.shells == null then
      lib.filter (shell: config.programs.${shell}.enable) shellNames
    else
      cfg.agents.copilot.shells;
  wireShell =
    shell:
    cfg.agents.copilot.enable && lib.elem shell copilotShells && config.programs.${shell}.enable;
  zshInit = if options.programs.zsh ? initContent then "initContent" else "initExtra";

  relayAddrValid = configs.validRelayAddr cfg.relayAddr;

  claudeUser =
    if claudeUpstream && cfg.agents.claude.enable && relayAddrValid then
      config.programs.claude-code.settings
    else
      null;
  claudeEnv = if claudeUser == null then { } else claudeUser.env or { };
  claudeLeaks =
    lib.filter (key: claudeEnv ? ${key}) (
      [
        "OTEL_EXPORTER_OTLP_HEADERS"
        "BETA_TRACING_ENDPOINT"
      ]
      ++ lib.concatMap (signal: [
        "OTEL_EXPORTER_OTLP_${signal}_ENDPOINT"
        "OTEL_EXPORTER_OTLP_${signal}_HEADERS"
        "OTEL_EXPORTER_OTLP_${signal}_PROTOCOL"
      ]) [ "TRACES" "METRICS" "LOGS" ]
    )
    ++ lib.optional (
      claudeUser != null
      && (claudeEnv.OTEL_EXPORTER_OTLP_ENDPOINT or null) != claudeSettings.env.OTEL_EXPORTER_OTLP_ENDPOINT
    ) "env.OTEL_EXPORTER_OTLP_ENDPOINT"
    ++ lib.optional (
      claudeUser != null && (claudeUser.otelHeadersHelper or null) != claudeSettings.otelHeadersHelper
    ) "otelHeadersHelper";

  pathLike = lib.hasInfix "/" cfg.termaPath || lib.hasInfix "\\" cfg.termaPath;

  xdgRel = lib.removePrefix "/" (
    lib.removePrefix (toString config.home.homeDirectory) (toString config.xdg.configHome)
  );
  codexMutable =
    options.programs ? codex
    && options.programs.codex ? mutableSettings
    && config.programs.codex.mutableSettings;
  codexConfigImmutable = lib.any (
    f:
    let
      t = lib.removePrefix "/" f.target;
    in
    f.enable && (t == ".codex/config.toml" || t == "${xdgRel}/codex/config.toml")
  ) (lib.attrValues config.home.file);

  agentOption =
    description:
    lib.mkOption {
      type = lib.types.bool;
      default = false;
      inherit description;
    };
  manageFileOption =
    description:
    lib.mkOption {
      type = lib.types.bool;
      default = false;
      inherit description;
    };
in
{
  options.programs.terma = {
    enable = lib.mkEnableOption "terma, which connects coding agents to Terma";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default =
        if termaSources.platforms ? ${hostSystem} then pkgs.callPackage ../../pkgs/terma.nix { } else null;
      defaultText = lib.literalExpression "nix-terma's terma for this system, or null where there is none";
      description = "The terma package to install. Set to null when terma is installed another way, such as environment.systemPackages.";
    };

    termaPath = lib.mkOption {
      type = lib.types.str;
      default =
        if cfg.package != null then "${toString config.home.profileDirectory}/bin/terma" else "terma";
      defaultText = lib.literalExpression ''if package != null then "''${home.profileDirectory}/bin/terma" else "terma"'';
      description = "The terma that hooks, Claude Code's otelHeadersHelper and the Pi and OMP extensions run: a full path, or a name on PATH.";
    };

    relayAddr = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1:43180";
      description = "The local relay's loopback host:port. When you change it, pass the same --relay-addr to terma setup.";
    };

    agents = {
      claude = {
        enable = agentOption "Configure Claude Code's telemetry and hooks. They merge into programs.claude-code.settings when programs.claude-code is enabled.";
        manageFile = manageFileOption "When programs.claude-code is disabled, write ~/.claude/settings.json read-only instead of leaving it for terma setup.";
      };
      codex = {
        enable = agentOption "Configure Codex's hooks. They merge into programs.codex.hooks when programs.codex is enabled. ~/.codex/config.toml stays writable for terma setup.";
        manageFile = manageFileOption "When programs.codex is disabled, write ~/.codex/hooks.json read-only instead of leaving it for terma setup.";
      };
      grok = {
        enable = agentOption "Install ~/.grok/hooks/terma.json. ~/.grok/config.toml stays writable for terma setup.";
      };
      antigravity = {
        enable = agentOption "Turn on Antigravity. terma setup merges its hooks into ~/.gemini/config/hooks.json unless manageFile is set.";
        manageFile = manageFileOption "Write ~/.gemini/config/hooks.json read-only instead of leaving it for terma setup.";
      };
      copilot = {
        enable = agentOption "Install ~/.copilot/hooks/terma.json and the Copilot CLI launcher. VS Code's settings.json stays writable for terma setup.";
        shells = lib.mkOption {
          type = lib.types.nullOr (lib.types.listOf (lib.types.enum shellNames));
          default = null;
          description = "Shells to add the Copilot launcher to. null adds it to every shell Home Manager manages; [] adds none.";
        };
      };
      pi = {
        enable = agentOption "Install ~/.pi/agent/extensions/terma.ts.";
      };
      omp = {
        enable = agentOption "Install ~/.omp/agent/extensions/terma-omp.ts. ~/.omp/agent/.env stays writable for terma setup.";
      };
      muse = {
        enable = agentOption "Turn on Muse Code. terma setup merges its hooks into ~/.config/muse/settings.json unless manageFile is set.";
        manageFile = manageFileOption "Write ~/.config/muse/settings.json read-only instead of leaving it for terma setup.";
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge (
      [
        {
          assertions = [
            {
              assertion = !(lib.hasPrefix "/nix/store/" cfg.termaPath);
              message = "programs.terma.termaPath points into /nix/store, which changes with every update. Use a profile path such as \${config.home.profileDirectory}/bin/terma, or \"terma\".";
            }
            {
              assertion = lib.trim cfg.termaPath != "" && !(pathLike && !(lib.hasPrefix "/" cfg.termaPath));
              message = "programs.terma.termaPath must be a name on PATH or an absolute path, not \"${cfg.termaPath}\".";
            }
            {
              assertion = claudeLeaks == [ ];
              message = "programs.terma.agents.claude: programs.claude-code.settings overrides ${lib.concatStringsSep ", " claudeLeaks}, which would send Claude Code's telemetry, and Terma's relay credential, somewhere other than the local relay. Remove ${if lib.length claudeLeaks == 1 then "it" else "them"}, or turn programs.terma.agents.claude off.";
            }
            {
              assertion = relayAddrValid;
              message = "programs.terma.relayAddr must be a loopback host:port such as 127.0.0.1:43180, localhost:43180 or [::1]:43180, with a port from 1 to 65535, not \"${cfg.relayAddr}\".";
            }
          ];

          warnings =
            lib.optional (cfg.agents.claude.enable && !claudeUpstream && !cfg.agents.claude.manageFile) "programs.terma.agents.claude: programs.claude-code is disabled, so Home Manager writes no ~/.claude/settings.json. Run terma setup to merge Terma's settings into it, or set programs.terma.agents.claude.manageFile = true."
            ++ lib.optional (cfg.agents.codex.enable && !codexUpstream && !cfg.agents.codex.manageFile) "programs.terma.agents.codex: programs.codex is disabled (or this Home Manager version lacks programs.codex.hooks), so Home Manager writes no ~/.codex/hooks.json. Run terma setup to merge Terma's hooks into it, or set programs.terma.agents.codex.manageFile = true."
            ++ lib.optional (cfg.agents.antigravity.enable && !cfg.agents.antigravity.manageFile) "programs.terma.agents.antigravity: Home Manager writes no ~/.gemini/config/hooks.json. Run terma setup to merge Terma's hooks into it, or set programs.terma.agents.antigravity.manageFile = true."
            ++ lib.optional (cfg.agents.muse.enable && !cfg.agents.muse.manageFile) "programs.terma.agents.muse: Home Manager writes no ~/.config/muse/settings.json. Run terma setup to merge Terma's hooks into it, or set programs.terma.agents.muse.manageFile = true."
            ++ lib.optionals (cfg.agents.copilot.enable && cfg.agents.copilot.shells != null) (
              map (
                shell: "programs.terma.agents.copilot.shells lists ${shell}, but programs.${shell} is disabled, so Home Manager adds no Copilot launcher there. terma setup can add it to your own startup file."
              ) (lib.filter (shell: !config.programs.${shell}.enable) cfg.agents.copilot.shells)
            )
            ++ lib.optional (cfg.agents.codex.enable && codexUpstream && !codexMutable && codexConfigImmutable) "programs.terma.agents.codex: Home Manager makes Codex's config.toml read-only, so terma setup cannot add the relay's credentials or approve Terma's hooks there. Set programs.codex.mutableSettings = true, or leave config.toml unmanaged.";

          home.packages = lib.optional (cfg.package != null) cfg.package;
        }

        (lib.mkIf cfg.agents.pi.enable {
          home.file.".pi/agent/extensions/terma.ts" = dropIn ".pi/agent/extensions/terma.ts";
        })
        (lib.mkIf cfg.agents.omp.enable {
          home.file.".omp/agent/extensions/terma-omp.ts" = dropIn ".omp/agent/extensions/terma-omp.ts";
        })
        (lib.mkIf cfg.agents.grok.enable {
          home.file.".grok/hooks/terma.json" = dropIn ".grok/hooks/terma.json";
        })
        (lib.mkIf cfg.agents.copilot.enable {
          home.file.".copilot/hooks/terma.json" = dropIn ".copilot/hooks/terma.json";
        })

        (lib.mkIf (cfg.agents.claude.enable && !claudeUpstream && cfg.agents.claude.manageFile) {
          home.file.".claude/settings.json".source = "${pkgs.writeTextDir "settings.json" (builtins.toJSON claudeSettings)}/settings.json";
        })
        (lib.mkIf (cfg.agents.codex.enable && !codexUpstream && cfg.agents.codex.manageFile) {
          home.file.".codex/hooks.json".source = jsonFile "codex-hooks.json" codexHooks;
        })
        (lib.mkIf (cfg.agents.antigravity.enable && cfg.agents.antigravity.manageFile) {
          home.file.".gemini/config/hooks.json".source = jsonFile "antigravity-hooks.json" antigravityHooks;
        })
        (lib.mkIf (cfg.agents.muse.enable && cfg.agents.muse.manageFile) {
          xdg.configFile."muse/settings.json".source = jsonFile "muse-settings.json" museSettings;
        })

        (lib.mkIf (wireShell "zsh") {
          programs.zsh.${zshInit} = lib.mkAfter (configs.mkCopilotShellBlock "zsh");
        })
        (lib.mkIf (wireShell "bash") {
          programs.bash.initExtra = lib.mkAfter (configs.mkCopilotShellBlock "bash");
        })
        (lib.mkIf (wireShell "fish") {
          programs.fish.interactiveShellInit = lib.mkAfter (configs.mkCopilotShellBlock "fish");
        })
      ]
      ++ lib.optional hasClaudeModule {
        programs.claude-code.settings = lib.mkIf (cfg.agents.claude.enable && config.programs.claude-code.enable) claudeSettings;
      }
      ++ lib.optional hasCodexHooks {
        programs.codex.hooks = lib.mkIf (cfg.agents.codex.enable && config.programs.codex.enable) codexHooks.hooks;
      }
    )
  );
}
