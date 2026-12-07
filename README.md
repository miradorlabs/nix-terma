# nix-terma

A Nix flake for [terma](https://github.com/miradorlabs/terma-cli), the CLI that connects
coding agents to Terma. It packages each terma release and has a Home Manager module that
writes the agents' hooks and extensions. Nothing it writes holds a secret, so nothing secret
lands in `/nix/store`.

Each terma release updates `sources.json` and `configs.json` here, after `nix flake check`
passes on the new commit.

## Home Manager

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    nix-terma.url = "github:miradorlabs/nix-terma";
    nix-terma.inputs.nixpkgs.follows = "nixpkgs";
  };
}
```

```nix
{ nix-terma, ... }:
{
  imports = [ nix-terma.homeManagerModules.default ];

  programs.terma = {
    enable = true;
    agents = {
      claude.enable = true;
      codex.enable = true;
      grok.enable = true;
      antigravity.enable = true;
      copilot.enable = true;
      pi.enable = true;
      omp.enable = true;
      muse.enable = true;
    };
  };
}
```

Then run `home-manager switch`, and `terma setup` once. Setup signs you in, starts the
local relay, and writes the files that hold the relay's token: `~/.codex/config.toml`,
`~/.grok/config.toml`, `~/.omp/agent/.env`, OpenCode's `terma.js` plugin and VS Code's
`settings.json`. Home Manager never writes those. Setup treats the read-only files Home
Manager wrote as already done.

Run `terma doctor` to check. It says terma updates through Nix: update the `nix-terma`
input (`nix flake update nix-terma`) and switch again. `terma update` will not replace a
Nix install.

### What each agent gets

| Agent | Home Manager writes | Left writable for `terma setup` |
| --- | --- | --- |
| Claude Code | `env`, `otelHeadersHelper` and hooks, merged into `programs.claude-code.settings` | `~/.claude/settings.json` when `programs.claude-code` is off |
| Codex | hooks, merged into `programs.codex.hooks` | `~/.codex/config.toml`; `~/.codex/hooks.json` when `programs.codex` is off |
| Grok | `~/.grok/hooks/terma.json` | `~/.grok/config.toml` |
| Antigravity | nothing, unless `manageFile = true` | `~/.gemini/config/hooks.json`, the status line settings |
| Copilot CLI | `~/.copilot/hooks/terma.json` and a `copilot` launcher in each shell Home Manager manages | VS Code's `settings.json` |
| Pi | `~/.pi/agent/extensions/terma.ts` | nothing; the extension asks `terma relay auth-header` for the token |
| OMP | `~/.omp/agent/extensions/terma-omp.ts` | `~/.omp/agent/.env` |
| Muse Code | nothing, unless `manageFile = true` | `~/.config/muse/settings.json` |

The four drop-in files (Grok, Copilot, Pi and OMP hooks and extensions) set `force = true`,
so a copy an earlier `curl | bash` install left behind is replaced on the first switch.

The module has no OpenCode option. OpenCode's hooks and the relay's token share one plugin
file, so `terma setup` writes it.

### Claude Code, Codex, Antigravity and Muse Code without their Home Manager modules

When `programs.claude-code` or `programs.codex` is off, the module writes no file for that
agent and warns, so `terma setup` can merge Terma's settings into the file you already have.
Antigravity and Muse Code have no Home Manager module, so the same holds for them. To let
Home Manager own the file instead, set `agents.<name>.manageFile = true`. That replaces the
whole file, so keep anything else you need in it through Home Manager. Muse Code's file goes
under `xdg.configHome`, where Muse Code looks for it.

To compose the settings yourself, `nix-terma.lib` has `mkClaudeSettings`, `mkCodexHooks`,
`mkAntigravityHooks`, `mkMuseSettings` and `mkCopilotShellBlock`. Merge them with
`lib.mkMerge` or by concatenating each hook event's list, not with `lib.recursiveUpdate`,
which drops one side's hooks.

### Options

| Option | Default | |
| --- | --- | --- |
| `programs.terma.package` | terma for your system | `null` when terma is installed another way, such as `environment.systemPackages` |
| `programs.terma.termaPath` | `${home.profileDirectory}/bin/terma`, or `terma` when `package = null` | The terma the hooks run: an absolute path or a name on PATH. Never a `/nix/store` path |
| `programs.terma.relayAddr` | `127.0.0.1:43180` | A loopback `host:port`. When you change it, run `terma setup --relay-addr <addr>` so the relay listens there |
| `programs.terma.agents.<name>.enable` | `false` | `claude`, `codex`, `grok`, `antigravity`, `copilot`, `pi`, `omp`, `muse` |
| `programs.terma.agents.{claude,codex,antigravity,muse}.manageFile` | `false` | Write the agent's file read-only instead of leaving it to `terma setup` |
| `programs.terma.agents.copilot.shells` | `null` | `null` wires every shell Home Manager manages; `[]` none |

`termaPath` and `relayAddr` are strings, not paths, so nothing is copied into the store.

### Things to know

- **Claude's status line.** The module leaves out Terma's status line. With a read-only
  `settings.json`, `terma setup` prints one `!` note for it and carries on. To have it, add
  it yourself:

  ```nix
  programs.claude-code.settings.statusLine = {
    type = "command";
    command = "command -v terma >/dev/null 2>&1 && exec terma hook statusline || exit 0";
  };
  ```

  Or set `programs.claude-code.mutableSettings = true`, and `terma setup` adds it in place.
- **Codex `config.toml`.** Any `programs.codex.settings`, MCP integration, plugins or
  marketplaces make Home Manager write `config.toml` read-only, and terma setup then cannot
  add the relay's credentials or approve Terma's hooks there. Set
  `programs.codex.mutableSettings = true`, as the module's warning says.
- **Codex hook order.** Codex approves each hook by its place in `hooks.json`. If you add
  Codex hooks ahead of Terma's, run `terma setup` again after switching so the approvals
  follow.
- **`programs.codex.hooks` as a path.** The module merges an attribute set. If you set
  `programs.codex.hooks` to a file or folder, turn `agents.codex.enable` off and add
  `nix-terma.lib.mkCodexHooks` to your own file.
- **fish.** The Copilot launcher goes into `config.fish` through
  `programs.fish.interactiveShellInit`. terma itself looks for it in
  `~/.config/fish/conf.d/terma.fish`, so from fish `terma doctor` reports the launcher
  missing until `terma setup` adds its own copy there. Both copies check
  `functions -q copilot`, so having two is harmless. The module never touches
  `conf.d/terma.fish`.
- **zsh.** With `programs.zsh.dotDir` set, export `ZDOTDIR` or run `terma setup` from zsh,
  so terma looks at `$ZDOTDIR/.zshrc`.
- **Custom relay address.** After changing `relayAddr`, run
  `terma setup --relay-addr <addr>` once.
- **Muse Code with `manageFile = true`.** Muse Code runs hooks without your environment, so
  `terma setup` writes `TERMA_ENV`, and any `TERMA_CONFIG_DIR`, `TERMA_STATE_DIR` or
  `XDG_DATA_HOME` moved from its default, into each Muse hook. The read-only file has none
  of them, so with any of those set, `terma doctor` reports Muse's hooks out of date. Leave
  `manageFile` off in that case.

## NixOS without Home Manager

```nix
environment.systemPackages = [ nix-terma.packages.${pkgs.stdenv.hostPlatform.system}.default ];
```

Or `nix profile add github:miradorlabs/nix-terma`. On Lix, or Nix before 2.30, use
`nix profile install github:miradorlabs/nix-terma`. Then run `terma setup`, which writes the
agents' files itself. With the overlay, `nixpkgs.overlays = [ nix-terma.overlays.default ]`
adds `pkgs.terma`.

For another config manager, `terma setup --print-config` prints every agent's
configuration except OpenCode's, which `terma setup` writes.

## Platforms

`x86_64-linux`, `aarch64-linux`, `aarch64-darwin` and `x86_64-darwin`. Intel Macs build
from the frozen `nixpkgs-26.05-darwin` branch, because nixpkgs 26.11 dropped
`x86_64-darwin`. CI evaluates all four, and builds and checks on Linux and Apple silicon.

## License

MIT. The terma binary also ships the SIL Open Font License for the Outfit font.
