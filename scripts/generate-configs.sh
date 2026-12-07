#!/usr/bin/env bash
set -euo pipefail

terma="${1:?usage: generate-configs.sh <terma binary> <configs.json>}"
out="${2:?usage: generate-configs.sh <terma binary> <configs.json>}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

print() {
  env -u HOME -u XDG_CONFIG_HOME "$terma" setup --print-config \
    --harness claude,codex,antigravity,copilot,muse \
    "--terma=$1" --relay-addr=127.0.0.1:43180 -o json
}

print /__TERMA_PATH_PLACEHOLDER__ > "$work/path.json"
print __TERMA_BARE_PLACEHOLDER__ > "$work/bare.json"
env -u HOME -u XDG_CONFIG_HOME "$terma" setup --print-config -o json > "$work/all.json"

agents="$(jq -c '[.[].agent] | sort' "$work/all.json")"
want='["antigravity","claude","codex","copilot","grok","muse","omp","pi"]'
if [ "$agents" != "$want" ]; then
  echo "generate-configs.sh: terma prints $agents, want $want" >&2
  exit 1
fi

targets="$(jq -c '[.[] | .agent as $a | .files[] | "\($a) \(.target) \(.merge)"] | sort' "$work/all.json")"
want_targets='["antigravity ~/.gemini/antigravity-cli/settings.json true","antigravity ~/.gemini/config/hooks.json true","claude ~/.claude/settings.json true","codex ~/.codex/hooks.json true","copilot ~/.bashrc true","copilot ~/.config/fish/conf.d/terma.fish true","copilot ~/.copilot/hooks/terma.json false","copilot ~/.zshrc true","grok ~/.grok/hooks/terma.json false","muse ~/.config/muse/settings.json true","omp ~/.omp/agent/extensions/terma-omp.ts false","pi ~/.pi/agent/extensions/terma.ts false"]'
if [ "$targets" != "$want_targets" ]; then
  echo "generate-configs.sh: terma prints files $targets, want $want_targets" >&2
  exit 1
fi

version="$(HOME="$work" "$terma" version | awk '{print $2}')"

jq -S -n --arg version "$version" \
  --slurpfile path "$work/path.json" --slurpfile bare "$work/bare.json" '
  def content($render; $target): [$render[] | .files[] | select(.target == $target) | .content] | if length == 1 then .[0] else error("want one \($target)") end;
  def json($target): {
    path: (content($path[0]; $target) | fromjson),
    bare: (content($bare[0]; $target) | fromjson)
  };
  {
    version: $version,
    claude: (json("~/.claude/settings.json") | map_values(del(.statusLine))),
    codex: json("~/.codex/hooks.json"),
    antigravity: json("~/.gemini/config/hooks.json"),
    muse: json("~/.config/muse/settings.json"),
    copilotShells: {
      zsh: content($path[0]; "~/.zshrc"),
      bash: content($path[0]; "~/.bashrc"),
      fish: content($path[0]; "~/.config/fish/conf.d/terma.fish")
    }
  }
  | if ([.copilotShells[]] != [content($bare[0]; "~/.zshrc"), content($bare[0]; "~/.bashrc"), content($bare[0]; "~/.config/fish/conf.d/terma.fish")])
    then error("Copilot launchers differ between path and bare renders") else . end
' > "$work/configs.json"

if grep -q -e '"Bearer ' -e 'ter_srv_' "$work/configs.json"; then
  echo "generate-configs.sh: configs.json holds a secret" >&2
  exit 1
fi

mv "$work/configs.json" "$out"
