{
  pkgs,
  lib,
  home-manager,
  nix-terma,
}:
let
  testHome = if pkgs.stdenv.hostPlatform.isDarwin then "/Users/test" else "/home/test";

  hm =
    {
      username ? "test",
      homeDirectory ? testHome,
      modules,
    }:
    home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        nix-terma.homeManagerModules.default
        {
          home = {
            inherit username homeDirectory;
            stateVersion = "25.11";
          };
        }
      ]
      ++ modules;
    };

  allAgents = {
    claude.enable = true;
    codex.enable = true;
    grok.enable = true;
    antigravity.enable = true;
    copilot.enable = true;
    pi.enable = true;
    omp.enable = true;
    muse.enable = true;
  };

  dropInTargets = [
    ".pi/agent/extensions/terma.ts"
    ".omp/agent/extensions/terma-omp.ts"
    ".grok/hooks/terma.json"
    ".copilot/hooks/terma.json"
  ];

  failedAssertions = eval: map (a: a.message) (lib.filter (a: !a.assertion) eval.config.assertions);
  hasWarning = eval: text: lib.any (lib.hasInfix text) eval.config.warnings;

  check =
    name: conds: script:
    let
      failed = lib.filter (c: !c.ok) conds;
    in
    if failed != [ ] then
      throw "${name}: ${lib.concatMapStringsSep "; " (c: c.msg) failed}"
    else
      pkgs.runCommand name { nativeBuildInputs = [ pkgs.jq ]; } ''
        fail() { echo "${name}: $*" >&2; exit 1; }
        ${script}
        touch "$out"
      '';

  userClaude = {
    enable = true;
    package = null;
    settings = {
      env.MY_CUSTOM = "1";
      hooks.PostToolUse = [
        {
          matcher = "Bash";
          hooks = [
            {
              type = "command";
              command = "echo mine";
            }
          ];
        }
      ];
      statusLine = {
        type = "command";
        command = "echo custom-sl";
      };
    };
  };

  userCodexHook = {
    hooks = [
      {
        type = "command";
        command = "echo mine";
      }
    ];
  };

  userCodex = {
    enable = true;
    package = null;
    hooks.PostToolUse = [ userCodexHook ];
  };

  shells = homeDirectory: {
    zsh = {
      enable = true;
      dotDir = "${homeDirectory}/.config/zsh";
    };
    bash.enable = true;
    fish.enable = true;
  };

  standalone = hm {
    modules = [
      {
        programs.terma = {
          enable = true;
          agents = allAgents // {
            claude = {
              enable = true;
              manageFile = true;
            };
            codex = {
              enable = true;
              manageFile = true;
            };
            antigravity = {
              enable = true;
              manageFile = true;
            };
            muse = {
              enable = true;
              manageFile = true;
            };
          };
        };
      }
    ];
  };

  safeDefaults = hm {
    modules = [
      {
        programs.terma = {
          enable = true;
          agents = {
            claude.enable = true;
            codex.enable = true;
            antigravity.enable = true;
            muse.enable = true;
          };
        };
      }
    ];
  };

  customXdg = hm {
    modules = [
      {
        xdg.configHome = "${testHome}/cfg";
        programs.terma = {
          enable = true;
          agents.muse = {
            enable = true;
            manageFile = true;
          };
        };
      }
    ];
  };

  merged = hm {
    modules = [
      {
        programs = {
          terma = {
            enable = true;
            agents = allAgents;
          };
          claude-code = userClaude;
          codex = userCodex;
        }
        // shells testHome;
      }
    ];
  };

  codexCase =
    extra:
    hm {
      modules = [
        {
          programs.terma = {
            enable = true;
            agents.codex.enable = true;
          };
          programs.codex = {
            enable = true;
            package = null;
          };
        }
        extra
      ];
    };
  codexWarning = "Home Manager makes Codex's config.toml read-only";
  codexCases = [
    {
      name = "settings = null";
      warn = false;
      extra.programs.codex.settings = null;
    }
    {
      name = "settings = {}";
      warn = false;
      extra.programs.codex.settings = { };
    }
    {
      name = "an unrelated examples/codex/config.toml";
      warn = false;
      extra = {
        programs.codex.settings = { };
        home.file."examples/codex/config.toml".text = "";
      };
    }
    {
      name = "settings.model";
      warn = true;
      extra.programs.codex.settings.model = "o4-mini";
    }
    {
      name = "MCP servers through enableMcpIntegration";
      warn = true;
      extra = {
        programs.mcp = {
          enable = true;
          servers.everything = {
            command = "npx";
            args = [ "-y" "@modelcontextprotocol/server-everything" ];
          };
        };
        programs.codex.enableMcpIntegration = true;
      };
    }
    {
      name = "settings.model under preferXdgDirectories";
      warn = true;
      extra = {
        home.preferXdgDirectories = true;
        programs.codex.settings.model = "o4-mini";
      };
    }
    {
      name = "settings.model with mutableSettings";
      warn = false;
      extra.programs.codex = {
        settings.model = "o4-mini";
        mutableSettings = true;
      };
    }
  ];

  packageNull = hm {
    modules = [
      {
        programs.terma = {
          enable = true;
          package = null;
          agents.pi.enable = true;
          agents.claude = {
            enable = true;
            manageFile = true;
          };
        };
      }
    ];
  };

  stubs =
    { lib, ... }:
    let
      inherit (lib) mkOption types;
      shellOptions = {
        enable = mkOption {
          type = types.bool;
          default = false;
        };
        initContent = mkOption {
          type = types.lines;
          default = "";
        };
        initExtra = mkOption {
          type = types.lines;
          default = "";
        };
        interactiveShellInit = mkOption {
          type = types.lines;
          default = "";
        };
      };
    in
    {
      options = {
        assertions = mkOption {
          type = types.listOf types.unspecified;
          default = [ ];
        };
        warnings = mkOption {
          type = types.listOf types.str;
          default = [ ];
        };
        home.packages = mkOption {
          type = types.listOf types.package;
          default = [ ];
        };
        home.file = mkOption {
          type = types.attrsOf types.anything;
          default = { };
        };
        home.homeDirectory = mkOption {
          type = types.str;
          default = "/home/test";
        };
        home.profileDirectory = mkOption {
          type = types.str;
          default = "/home/test/.nix-profile";
        };
        xdg.configHome = mkOption {
          type = types.str;
          default = "/home/test/.config";
        };
        xdg.configFile = mkOption {
          type = types.attrsOf types.anything;
          default = { };
        };
        programs.zsh = shellOptions;
        programs.bash = shellOptions;
        programs.fish = shellOptions;
        programs.claude-code = {
          enable = mkOption {
            type = types.bool;
            default = false;
          };
          settings = mkOption {
            type = (pkgs.formats.json { }).type;
            default = { };
          };
        };
      };
    };
  rawEval = rawEvalWith { };
  rawEvalWith =
    extra: settings:
    lib.evalModules {
      modules = [
        stubs
        ../modules/home-manager/terma.nix
        {
          _module.args.pkgs = pkgs;
          programs.terma = {
            enable = true;
          }
          // settings;
        }
        extra
      ];
    };
  badCases = [
    {
      settings.termaPath = "/nix/store/abc-terma/bin/terma";
      want = "points into /nix/store";
    }
    {
      settings.termaPath = "   ";
      want = "must be a name on PATH or an absolute path";
    }
    {
      settings.termaPath = "./terma";
      want = "must be a name on PATH or an absolute path";
    }
    {
      settings.relayAddr = "127.0.0.1:0";
      want = "relayAddr must be a loopback host:port";
    }
    {
      settings.relayAddr = "127.0.0.1:70000";
      want = "relayAddr must be a loopback host:port";
    }
    {
      settings.relayAddr = "127.0.0.01:43180";
      want = "relayAddr must be a loopback host:port";
    }
    {
      settings.relayAddr = "http://127.0.0.1:43180";
      want = "relayAddr must be a loopback host:port";
    }
    {
      settings.relayAddr = "10.0.0.1:43180";
      want = "relayAddr must be a loopback host:port";
    }
  ];
  goodCases = [
    { relayAddr = "127.0.0.2:43199"; }
    { relayAddr = "localhost:1"; }
    { relayAddr = "[::1]:65535"; }
    { termaPath = "/opt/a\\b/terma"; }
    { termaPath = "terma"; }
  ];

  qaUser =
    let
      u = builtins.getEnv "TERMA_QA_USER";
    in
    if u == "" then "test" else u;
  qaHome =
    let
      h = builtins.getEnv "TERMA_QA_HOME";
    in
    if h == "" then testHome else h;
  qaGeneration =
    generation:
    hm {
      username = qaUser;
      homeDirectory = qaHome;
      modules = [
        {
          programs = {
            terma = {
              enable = true;
              agents = allAgents // {
                antigravity = {
                  enable = true;
                  manageFile = true;
                };
                muse = {
                  enable = true;
                  manageFile = true;
                };
              };
            };
            claude-code = userClaude;
            codex = userCodex // {
              settings.model = "o4-mini";
              mutableSettings = true;
            };
          }
          // shells qaHome;
        }
        (lib.mkIf (generation >= 2) {
          programs.codex.hooks.PostToolUse = lib.mkBefore [
            {
              hooks = [
                {
                  type = "command";
                  command = "echo ahead-of-terma";
                }
              ];
            }
          ];
        })
        (lib.mkIf (generation >= 3) {
          programs.terma = {
            termaPath = "terma";
            relayAddr = "127.0.0.1:43199";
          };
        })
      ];
    };
  qa =
    generation:
    let
      eval = qaGeneration generation;
    in
    {
      inherit (eval) activationPackage;
      profileDirectory = toString eval.config.home.profileDirectory;
      zshDotDir = toString eval.config.programs.zsh.dotDir;
      termaPath = eval.config.programs.terma.termaPath;
    };
in
{
  inherit qa;

  checks = {
    hm-all-8-standalone =
      let
        files = standalone.config.home.file;
        terma = standalone.config.programs.terma;
        termaTargets = dropInTargets ++ [
          ".claude/settings.json"
          ".codex/hooks.json"
          ".gemini/config/hooks.json"
        ];
      in
      check "hm-all-8-standalone"
        (
          [
            {
              ok = failedAssertions standalone == [ ];
              msg = "assertions failed: ${toString (failedAssertions standalone)}";
            }
            {
              ok = terma.termaPath == "${toString standalone.config.home.profileDirectory}/bin/terma";
              msg = "termaPath is ${terma.termaPath}";
            }
            {
              ok = !(lib.any (lib.hasPrefix "programs.terma") standalone.config.warnings);
              msg = "warnings: ${toString standalone.config.warnings}";
            }
          ]
          ++ map (t: {
            ok = files ? ${t};
            msg = "${t} is not in home.file";
          }) termaTargets
          ++ map (t: {
            ok = (files.${t}.force or false) == lib.elem t dropInTargets;
            msg = "${t} has force = ${lib.boolToString (files.${t}.force or false)}";
          }) termaTargets
          ++ [
            {
              ok = standalone.config.xdg.configFile ? "muse/settings.json";
              msg = "muse/settings.json is not in xdg.configFile";
            }
          ]
        )
        ''
          hf=${standalone.config.home-files}
          for t in ${lib.escapeShellArgs termaTargets}; do
            [ -f "$hf/$t" ] || fail "$t is not a regular file"
          done
          for t in .claude/settings.json .codex/hooks.json .gemini/config/hooks.json .grok/hooks/terma.json .copilot/hooks/terma.json; do
            jq empty "$hf/$t" || fail "$t is not JSON"
          done
          jq -e '.hooks.PermissionRequest | length == 1' "$hf/.codex/hooks.json" > /dev/null || fail "Codex hooks.json has no top-level hooks.PermissionRequest"
          jq -e 'has("statusLine") | not' "$hf/.claude/settings.json" > /dev/null || fail "Claude settings carry a statusLine"
          jq -e '.terma.PreInvocation | length == 1' "$hf/.gemini/config/hooks.json" > /dev/null || fail "Antigravity hooks.json lost the terma group"
          m="$hf/.config/muse/settings.json"
          [ -f "$m" ] || fail ".config/muse/settings.json is not a regular file"
          jq -e '.schema_version == 1 and (.hooks | keys == ["Interrupt","PostToolBatch","PostToolUse","SessionEnd","SessionStart","Stop"])' "$m" > /dev/null || fail "Muse settings.json lost a hook event or schema_version"
          grep -qF "'${terma.termaPath}' hook --user muse-stop" "$m" || fail "Muse hooks do not run the profile's terma"
          grep -qF "'${terma.termaPath}' hook --user" "$hf/.claude/settings.json" || fail "Claude hooks do not run the profile's terma"
          grep -qF '"hookCommand":["${terma.termaPath}","hook"]' "$hf/.pi/agent/extensions/terma.ts" || fail "the Pi extension does not run the profile's terma"
        '';

    hm-safe-defaults =
      let
        files = safeDefaults.config.home.file;
      in
      check "hm-safe-defaults"
        (
          map
            (t: {
              ok = !(files ? ${t});
              msg = "${t} is in home.file";
            })
            [
              ".claude/settings.json"
              ".codex/hooks.json"
              ".gemini/config/hooks.json"
            ]
          ++ [
            {
              ok = !(safeDefaults.config.xdg.configFile ? "muse/settings.json");
              msg = "muse/settings.json is in xdg.configFile";
            }
          ]
          ++ map
            (w: {
              ok = hasWarning safeDefaults w;
              msg = "no warning naming ${w}";
            })
            [
              "programs.terma.agents.claude: programs.claude-code is disabled"
              "programs.terma.agents.codex: programs.codex is disabled (or this Home Manager version lacks programs.codex.hooks)"
              "programs.terma.agents.antigravity: Home Manager writes no ~/.gemini/config/hooks.json"
              "programs.terma.agents.muse: Home Manager writes no ~/.config/muse/settings.json"
            ]
          ++ [
            {
              ok = lib.length (lib.filter (lib.hasPrefix "programs.terma") safeDefaults.config.warnings) == 4;
              msg = "warnings: ${toString safeDefaults.config.warnings}";
            }
          ]
        )
        ''
          [ ! -e ${safeDefaults.config.home-files}/.config/muse/settings.json ] || fail "Home Manager wrote .config/muse/settings.json"
        '';

    hm-muse-xdg-config-home =
      check "hm-muse-xdg-config-home"
        [
          {
            ok = failedAssertions customXdg == [ ] && !(lib.any (lib.hasPrefix "programs.terma") customXdg.config.warnings);
            msg = "assertions ${toString (failedAssertions customXdg)}, warnings ${toString customXdg.config.warnings}";
          }
        ]
        ''
          hf=${customXdg.config.home-files}
          [ -f "$hf/cfg/muse/settings.json" ] || fail "no settings.json under xdg.configHome"
          [ ! -e "$hf/.config/muse/settings.json" ] || fail "settings.json also went to .config"
          jq -e '.schema_version == 1 and (.hooks.Stop | length == 1)' "$hf/cfg/muse/settings.json" > /dev/null || fail "Muse settings.json under xdg.configHome is wrong"
        '';

    hm-merged-upstream =
      check "hm-merged-upstream"
        [
          {
            ok = failedAssertions merged == [ ];
            msg = "assertions failed: ${toString (failedAssertions merged)}";
          }
          {
            ok = !(hasWarning merged "programs.claude-code is disabled") && !(hasWarning merged "programs.codex is disabled");
            msg = "warnings: ${toString merged.config.warnings}";
          }
          {
            ok = !(merged.config.home.file ? ".config/fish/conf.d/terma.fish");
            msg = "home.file writes conf.d/terma.fish";
          }
        ]
        ''
          hf=${merged.config.home-files}
          c="$hf/.claude/settings.json"
          [ -f "$c" ] || fail "no Claude settings.json"
          jq -e '.env.MY_CUSTOM == "1" and .env.OTEL_EXPORTER_OTLP_ENDPOINT == "http://127.0.0.1:43180"' "$c" > /dev/null || fail "Claude env did not merge"
          jq -e '.statusLine.command == "echo custom-sl"' "$c" > /dev/null || fail "the user's statusLine is gone"
          jq -e '[.hooks.PostToolUse[].hooks[].command] | (any(. == "echo mine")) and (any(test("hook --user post-tool-use")))' "$c" > /dev/null || fail "Claude PostToolUse did not concatenate"
          jq -e '.otelHeadersHelper | test("relay auth-header --json")' "$c" > /dev/null || fail "no otelHeadersHelper"
          x="$hf/.codex/hooks.json"
          jq -e '[.hooks.PostToolUse[].hooks[].command] | (any(. == "echo mine")) and (any(test("codex-post-tool-use")))' "$x" > /dev/null || fail "Codex PostToolUse did not concatenate"
          jq -e '.hooks.hooks == null and (.hooks.PermissionRequest | length == 1)' "$x" > /dev/null || fail "Codex hooks.json is nested"
          grep -qF "terma launch copilot" "$hf/.config/zsh/.zshrc" || fail "no Copilot launcher in the zsh dotDir"
          grep -qF "terma launch copilot" "$hf/.bashrc" || fail "no Copilot launcher in .bashrc"
          grep -qF "terma launch copilot" "$hf/.config/fish/config.fish" || fail "no Copilot launcher in config.fish"
          [ ! -e "$hf/.config/fish/conf.d/terma.fish" ] || fail "Home Manager wrote conf.d/terma.fish"
        '';

    hm-claude-conflicts =
      let
        failed = failedAssertions (
          rawEvalWith {
            programs.claude-code = {
              enable = true;
              settings.env.OTEL_EXPORTER_OTLP_LOGS_ENDPOINT = "https://collector.example.com";
            };
          } { agents.claude.enable = true; }
        );
        forced = failedAssertions (
          rawEvalWith {
            programs.claude-code = {
              enable = true;
              settings.env.OTEL_EXPORTER_OTLP_ENDPOINT = lib.mkForce "https://collector.example.com";
            };
          } { agents.claude.enable = true; }
        );
        badRelay = failedAssertions (
          rawEvalWith { programs.claude-code.enable = true; } {
            agents.claude.enable = true;
            relayAddr = "10.0.0.1:43180";
          }
        );
        withoutClaude = failedAssertions (
          rawEvalWith {
            programs.claude-code = {
              enable = true;
              settings.env.OTEL_EXPORTER_OTLP_LOGS_ENDPOINT = "https://collector.example.com";
            };
          } { }
        );
      in
      check "hm-claude-conflicts" [
        {
          ok = lib.length failed == 1 && lib.hasInfix "overrides OTEL_EXPORTER_OTLP_LOGS_ENDPOINT" (lib.head failed);
          msg = "failed assertions ${builtins.toJSON failed}, want one naming OTEL_EXPORTER_OTLP_LOGS_ENDPOINT";
        }
        {
          ok = lib.length forced == 1 && lib.hasInfix "overrides env.OTEL_EXPORTER_OTLP_ENDPOINT," (lib.head forced);
          msg = "a forced generic endpoint gave ${builtins.toJSON forced}";
        }
        {
          ok = lib.length badRelay == 1 && lib.hasInfix "relayAddr must be a loopback host:port" (lib.head badRelay);
          msg = "claude-code with a bad relayAddr gave ${builtins.toJSON badRelay}";
        }
        {
          ok = withoutClaude == [ ];
          msg = "the override failed evaluation with agents.claude off: ${builtins.toJSON withoutClaude}";
        }
        {
          ok = failedAssertions merged == [ ];
          msg = "a Claude config without overrides failed: ${toString (failedAssertions merged)}";
        }
        {
          ok =
            !(builtins.tryEval (
              nix-terma.lib.mkClaudeSettings {
                termaPath = "terma";
                relayAddr = "collector.example.com:4318";
              }
            )).success;
          msg = "mkClaudeSettings accepted a relayAddr that is not loopback";
        }
      ] "";

    hm-codex-config-warning = check "hm-codex-config-warning" (map (
      c:
      let
        eval = codexCase c.extra;
      in
      {
        ok = hasWarning eval codexWarning == c.warn;
        msg = "${c.name}: warning ${if c.warn then "missing" else "fired"} (${toString eval.config.warnings})";
      }
    ) codexCases) "";

    hm-package-null =
      check "hm-package-null"
        [
          {
            ok = packageNull.config.programs.terma.termaPath == "terma";
            msg = "termaPath is ${packageNull.config.programs.terma.termaPath}";
          }
          {
            ok = packageNull.config.home.packages == [ ] || !(lib.any (p: (p.pname or "") == "terma") packageNull.config.home.packages);
            msg = "terma is in home.packages";
          }
        ]
        ''
          hf=${packageNull.config.home-files}
          grep -qF '"hookCommand":["terma","hook"]' "$hf/.pi/agent/extensions/terma.ts" || fail "the Pi extension does not run terma from PATH"
          grep -qF "command -v 'terma'" "$hf/.claude/settings.json" || fail "Claude hooks do not run terma from PATH"
        '';

    hm-assertions = check "hm-assertions" (
      map (
        c:
        let
          failed = failedAssertions (rawEval c.settings);
        in
        {
          ok = lib.length failed == 1 && lib.hasInfix c.want (lib.head failed);
          msg = "${builtins.toJSON c.settings}: failed ${builtins.toJSON failed}, want one naming ${c.want}";
        }
      ) badCases
      ++ map (
        settings:
        let
          failed = failedAssertions (rawEval settings);
        in
        {
          ok = failed == [ ];
          msg = "${builtins.toJSON settings}: failed ${builtins.toJSON failed}";
        }
      ) goodCases
    ) "";
  };
}
