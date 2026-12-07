{
  lib,
  callPackage,
  runCommand,
  writeText,
  jq,
  terma,
  configs,
}:
let
  mkDropIns = callPackage ../lib/drop-ins.nix { };
  cases = [
    {
      name = "profile";
      termaPath = "/etc/profiles/per-user/test/bin/terma";
      relayAddr = "127.0.0.1:43180";
    }
    {
      name = "bare";
      termaPath = "terma";
      relayAddr = "127.0.0.1:43180";
    }
    {
      name = "quoted";
      termaPath = "/Users/Jo O'Neil/.nix-profile/bin/terma";
      relayAddr = "127.0.0.2:43199";
    }
    {
      name = "backslash";
      termaPath = "/opt/a\\b \"c\" $d/bin/terma";
      relayAddr = "localhost:43181";
    }
  ];
  expected = map (c: {
    inherit (c) name termaPath relayAddr;
    claude = configs.mkClaudeSettings { inherit (c) termaPath relayAddr; };
    codex = configs.mkCodexHooks { inherit (c) termaPath; };
    antigravity = configs.mkAntigravityHooks { inherit (c) termaPath; };
    muse = configs.mkMuseSettings { inherit (c) termaPath; };
    shells = lib.genAttrs [ "zsh" "bash" "fish" ] configs.mkCopilotShellBlock;
    dropIns = "${mkDropIns {
      inherit terma;
      inherit (c) termaPath relayAddr;
    }}";
  }) cases;
  expectedFile = writeText "terma-expected-configs.json" (builtins.toJSON expected);
in
runCommand "terma-declarative-drift"
  {
    nativeBuildInputs = [ jq ];
  }
  ''
    fail() { echo "declarative-drift: $*" >&2; exit 1; }
    terma=${lib.getExe' terma "terma"}
    exp=${expectedFile}
    print() { HOME="$TMPDIR" "$terma" setup --print-config "$@" -o json; }
    content() { jq -erj --arg t "$2" '[.[] | .files[] | select(.target == $t) | .content] | if length == 1 then .[0] else error("want one \($t)") end' "$1"; }

    n=$(jq length "$exp")
    for i in $(seq 0 $((n - 1))); do
      name=$(jq -r ".[$i].name" "$exp")
      termaPath=$(jq -r ".[$i].termaPath" "$exp")
      relayAddr=$(jq -r ".[$i].relayAddr" "$exp")
      print "--terma=$termaPath" "--relay-addr=$relayAddr" > "$name.json"

      content "$name.json" "~/.claude/settings.json" | jq -S 'del(.statusLine)' > got.json
      jq -S ".[$i].claude" "$exp" > want.json
      cmp -s got.json want.json || { diff got.json want.json >&2; fail "$name: Claude settings drifted"; }

      content "$name.json" "~/.codex/hooks.json" | jq -S . > got.json
      jq -S ".[$i].codex" "$exp" > want.json
      cmp -s got.json want.json || { diff got.json want.json >&2; fail "$name: Codex hooks drifted"; }

      content "$name.json" "~/.gemini/config/hooks.json" | jq -S . > got.json
      jq -S ".[$i].antigravity" "$exp" > want.json
      cmp -s got.json want.json || { diff got.json want.json >&2; fail "$name: Antigravity hooks drifted"; }

      content "$name.json" "~/.config/muse/settings.json" | jq -S . > got.json
      jq -S ".[$i].muse" "$exp" > want.json
      cmp -s got.json want.json || { diff got.json want.json >&2; fail "$name: Muse settings drifted"; }

      for pair in "zsh ~/.zshrc" "bash ~/.bashrc" "fish ~/.config/fish/conf.d/terma.fish"; do
        set -- $pair
        content "$name.json" "$2" > got.txt
        jq -erj ".[$i].shells.$1" "$exp" > want.txt
        cmp -s got.txt want.txt || { diff got.txt want.txt >&2; fail "$name: $1 Copilot launcher drifted"; }
      done

      dropIns=$(jq -r ".[$i].dropIns" "$exp")
      for target in .pi/agent/extensions/terma.ts .omp/agent/extensions/terma-omp.ts .grok/hooks/terma.json .copilot/hooks/terma.json; do
        content "$name.json" "~/$target" > got.txt
        cmp -s got.txt "$dropIns/$target" || fail "$name: $target differs from the Home Manager drop-in"
      done
    done

    jq -e '[.[].agent] | sort == ["antigravity","claude","codex","copilot","grok","muse","omp","pi"]' profile.json > /dev/null \
      || fail "terma prints agents $(jq -c '[.[].agent]' profile.json)"
    covered='["~/.claude/settings.json","~/.codex/hooks.json","~/.gemini/config/hooks.json","~/.config/muse/settings.json","~/.zshrc","~/.bashrc","~/.config/fish/conf.d/terma.fish","~/.pi/agent/extensions/terma.ts","~/.omp/agent/extensions/terma-omp.ts","~/.grok/hooks/terma.json","~/.copilot/hooks/terma.json"]'
    left=$(jq -c --argjson c "$covered" '[.[] | .files[] | .target] - $c' profile.json)
    [ "$left" = '["~/.gemini/antigravity-cli/settings.json"]' ] || fail "files nix-terma leaves out: $left"
    missing=$(jq -c --argjson c "$covered" '$c - [.[] | .files[] | .target]' profile.json)
    [ "$missing" = '[]' ] || fail "terma no longer prints $missing"
    omitted=$(content profile.json "~/.claude/settings.json" | jq -c --slurpfile e "$exp" 'keys - ($e[0][0].claude | keys)')
    [ "$omitted" = '["statusLine"]' ] || fail "Claude keys nix-terma leaves out: $omitted"
    for t in "~/.zshrc" "~/.bashrc" "~/.config/fish/conf.d/terma.fish"; do
      cmp -s <(content profile.json "$t") <(content bare.json "$t") || fail "$t differs between path and bare renders"
    done
    echo ok > "$out"
  ''
