#!/usr/bin/env bash
set -uo pipefail

[ "${TERMA_QA_DISPOSABLE_HOME:-}" = 1 ] || {
  echo "qa-real-agents.sh activates Home Manager and writes agent files in $HOME: run it only in a throwaway sandbox, with TERMA_QA_DISPOSABLE_HOME=1" >&2
  exit 1
}
WORK="${WORK:-$HOME/qa-nix-terma}"
LOGS="$WORK/logs/agents"
AGENTS="$WORK/agents"
HERE="$(cd "$(dirname "$0")" && pwd)"
NIXPKGS="$(jq -r '.nodes.nixpkgs.locked | "github:\(.owner)/\(.repo)/\(.rev)"' "$WORK/nix-terma/flake.lock")"
mkdir -p "$LOGS" "$AGENTS"
PROFILE_DIR="$(jq -r .profile "$WORK/activate.json")"
PROFILE_BIN="$PROFILE_DIR/bin/terma"
export PATH="$PROFILE_DIR/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/bin"
export TERMA_ENV=dev TERMA_NO_UPDATE_CHECK=1
export TERMA_AUTH_URL="http://127.0.0.1:18472" TERMA_API_URL="http://127.0.0.1:18472" TERMA_APP_URL="http://127.0.0.1:18472" TERMA_OTLP_URL="http://127.0.0.1:18472"

summary="$LOGS/summary.txt"
: > "$summary"
result() { echo "$1: $2" | tee -a "$summary"; }

hook_calls() {
  grep -E 'execve\(' "$1" | grep -F "$PROFILE_BIN" | grep -oE '"hook", ("--user", )?"[a-z-]+"' | sort | uniq -c
}

traced() {
  local name=$1 secs=$2
  shift 2
  strace -f -qq -s 256 -e trace=execve -o "$LOGS/$name.strace" timeout -k 5 "$secs" "$@" < /dev/null > "$LOGS/$name.out" 2>&1
  echo "exit $?" >> "$LOGS/$name.out"
}

say() { printf '\n=== %s\n' "$*" | tee -a "$summary"; }

say "generation 1 again, signed in"
"$WORK/hm-gen-1/activate" > "$LOGS/activate-gen1.txt" 2>&1 || result activate FAIL
if TERMA_API_KEY=ter_srv_CANARY_QA_SECRET "$PROFILE_BIN" setup --no-browser --yes --insecure-storage --relay-service off \
  --harness claude,codex,grok,antigravity,copilot,pi,omp > "$LOGS/setup.txt" 2>&1; then
  result setup ok
else
  result setup FAIL
fi

say "Node 22 loads the symlinked Pi and OMP extensions"
nix build "$NIXPKGS#nodejs_22" --out-link "$AGENTS/node22" > "$LOGS/node22-build.txt" 2>&1
NODE22="$AGENTS/node22/bin/node"
export PATH="$AGENTS/node22/bin:$PATH"
"$NODE22" --version | tee -a "$summary"
for kind in pi omp; do
  ext="$HOME/.pi/agent/extensions/terma.ts"
  [ "$kind" = omp ] && ext="$HOME/.omp/agent/extensions/terma-omp.ts"
  (cd "$WORK" && "$NODE22" "$HERE/dropin-probe.mjs" "$kind" "$ext" "$LOGS/node-$kind.json") > "$LOGS/node-$kind.out" 2>&1
  if jq -e --arg bin "$PROFILE_BIN" '.link and (.real | startswith("/nix/store/")) and (.handlers | index("session_start")) and ([.spawned[] | select(.cmd == $bin and (.args | index("hook")) and .exit == 0 and (.stdin | length > 0))] | length >= 3)' "$LOGS/node-$kind.json" > /dev/null 2>&1; then
    result "node22 $kind" "ok: handlers $(jq -c .handlers "$LOGS/node-$kind.json"); hooks run $(jq -c '[.spawned[] | select(.args) | "\(.args[-1]) exit \(.exit)"]' "$LOGS/node-$kind.json"); posts $(jq -c '[.posts[].url]' "$LOGS/node-$kind.json")"
  else
    result "node22 $kind" "FAIL $(head -c 600 "$LOGS/node-$kind.out" "$LOGS/node-$kind.json" 2>/dev/null | tr '\n' ' ')"
  fi
done

npm_agent() {
  local name=$1 pkg=$2
  if [ ! -x "$AGENTS/$name/node_modules/.bin/$name" ]; then
    npm install --silent --no-audit --no-fund --prefix "$AGENTS/$name" "$pkg" > "$LOGS/$name-install.txt" 2>&1
  fi
  [ -x "$AGENTS/$name/node_modules/.bin/$name" ] && echo "$AGENTS/$name/node_modules/.bin/$name"
}

say "real Codex"
if codex="$(npm_agent codex @openai/codex@latest)"; then
  "$codex" --version | tee -a "$summary"
  mkdir -p "$WORK/repo" && (cd "$WORK/repo" && git init -q 2>/dev/null)
  (cd "$WORK/repo" && traced codex 60 "$codex" exec --skip-git-repo-check \
    -c 'model_provider="fake"' -c 'model_providers.fake.name="fake"' -c 'model_providers.fake.base_url="http://127.0.0.1:9/v1"' \
    -c 'model_providers.fake.wire_api="responses"' -c 'model_providers.fake.requires_openai_auth=false' -m m "say hi")
  calls="$(hook_calls "$LOGS/codex.strace")"
  echo "$calls" > "$LOGS/codex.hooks"
  if grep -q "codex-session-start\|codex-user-prompt-submit" <<<"$calls"; then
    result codex "ok: $(tr -s ' \n' ' ' <<<"$calls")"
  else
    result codex "FAIL no Terma hook ran: $(grep -i 'hook\|trust\|untrusted' "$LOGS/codex.out" | head -5 | tr '\n' ' ')"
  fi
else
  result codex "not installable: $(tail -3 "$LOGS/codex-install.txt" | tr '\n' ' ')"
fi

say "real Pi"
if pi="$(npm_agent pi @earendil-works/pi-coding-agent@latest)"; then
  "$pi" --version 2>&1 | tee -a "$summary"
  [ -f "$HOME/.pi/agent/models.json" ] || printf '%s\n' '{"providers":{"fake":{"baseUrl":"http://127.0.0.1:9/v1","api":"openai-completions","apiKey":"synthetic","models":[{"id":"m"}]}}}' > "$HOME/.pi/agent/models.json"
  (cd "$WORK/repo" && traced pi 40 "$pi" -p --model fake/m --offline --no-context-files --no-skills "say hi")
  calls="$(hook_calls "$LOGS/pi.strace")"
  echo "$calls" > "$LOGS/pi.hooks"
  auth="$(grep -F "$PROFILE_BIN" "$LOGS/pi.strace" | grep -c '"relay", "auth-header"')"
  if grep -q "pi-" <<<"$calls"; then
    result pi "ok: $(tr -s ' \n' ' ' <<<"$calls") auth-header runs $auth"
  else
    result pi "FAIL no Terma hook ran: $(tail -5 "$LOGS/pi.out" | tr '\n' ' ')"
  fi
else
  result pi "not installable: $(tail -3 "$LOGS/pi-install.txt" | tr '\n' ' ')"
fi

say "real OMP"
omp="$AGENTS/omp-19.1.1"
if [ ! -x "$omp" ]; then
  base=https://github.com/can1357/oh-my-pi/releases/download/v19.1.1
  curl -fsSL -o "$AGENTS/omp-download" "$base/omp-linux-x64"
  curl -fsSL -o "$AGENTS/omp-SHA256SUMS.txt" "$base/SHA256SUMS.txt"
  want="$(grep ' omp-linux-x64$' "$AGENTS/omp-SHA256SUMS.txt" | awk '{print $1}')"
  if [ -n "$want" ] && [ "$(sha256sum "$AGENTS/omp-download" | awk '{print $1}')" = "$want" ]; then
    chmod +x "$AGENTS/omp-download"
    mv "$AGENTS/omp-download" "$omp"
  fi
fi
if [ -x "$omp" ]; then
  printf 'providers:\n  fake:\n    baseUrl: http://127.0.0.1:9/v1\n    api: openai-completions\n    apiKey: synthetic\n    models:\n      - id: m\n' > "$HOME/.omp/agent/models.yml"
  (cd "$WORK/repo" && traced omp 30 "$omp" -p "say hi" --model fake/m)
  calls="$(hook_calls "$LOGS/omp.strace")"
  echo "$calls" > "$LOGS/omp.hooks"
  if grep -q "omp-" <<<"$calls"; then
    result omp "ok: $(tr -s ' \n' ' ' <<<"$calls")"
  else
    result omp "FAIL no Terma hook ran: $(tail -5 "$LOGS/omp.out" | tr '\n' ' ')"
  fi
else
  result omp "not installable: download or checksum failed"
fi

say "real Grok"
if grok="$(npm_agent grok @xai-official/grok@latest)"; then
  "$grok" --version 2>&1 | head -1 | tee -a "$summary"
  if ! grep -q 'model.fake' "$HOME/.grok/config.toml"; then
    printf '\n[models]\ndefault = "fake"\n\n[model.fake]\nmodel = "fake"\nbase_url = "http://127.0.0.1:9/v1"\napi_key = "synthetic"\ncontext_window = 128000\n' >> "$HOME/.grok/config.toml"
  fi
  (cd "$WORK/repo" && GROK_DISABLE_AUTOUPDATER=1 traced grok 40 "$grok" -p "say hi" -m fake --always-approve --output-format json)
  calls="$(hook_calls "$LOGS/grok.strace")"
  echo "$calls" > "$LOGS/grok.hooks"
  if grep -q "grok-" <<<"$calls"; then
    result grok "ok: $(tr -s ' \n' ' ' <<<"$calls")"
  else
    result grok "FAIL no Terma hook ran: $(tail -5 "$LOGS/grok.out" | tr '\n' ' ')"
  fi
else
  result grok "not installable: $(tail -3 "$LOGS/grok-install.txt" | tr '\n' ' ')"
fi

say "real Copilot CLI"
if copilot="$(npm_agent copilot @github/copilot@latest)"; then
  "$copilot" --version 2>&1 | head -1 | tee -a "$summary"
  mkdir -p "$AGENTS/copilot-bin" && ln -sf "$copilot" "$AGENTS/copilot-bin/copilot"
  (cd "$WORK/repo" && PATH="$AGENTS/copilot-bin:$PATH" COPILOT_PROVIDER_TYPE=anthropic COPILOT_PROVIDER_BASE_URL=http://127.0.0.1:9 \
    COPILOT_PROVIDER_API_KEY=synthetic COPILOT_MODEL=m traced copilot 40 "$PROFILE_BIN" launch copilot -- -p "say hi" --allow-all-tools --no-color)
  calls="$(grep -E 'execve\(' "$LOGS/copilot.strace" | grep -oE '"hook", ("--user", )?"[a-z-]+"|"launch", "copilot"' | sort | uniq -c)"
  echo "$calls" > "$LOGS/copilot.hooks"
  if grep -q "copilot-" <<<"$calls"; then
    result copilot "ok: $(tr -s ' \n' ' ' <<<"$calls")"
  else
    result copilot "FAIL no Terma hook ran: $(tail -5 "$LOGS/copilot.out" | tr '\n' ' ')"
  fi
else
  result copilot "not installable: $(tail -3 "$LOGS/copilot-install.txt" | tr '\n' ' ')"
fi

say "the Home Manager files are still store symlinks"
for t in .codex/hooks.json .pi/agent/extensions/terma.ts .omp/agent/extensions/terma-omp.ts .grok/hooks/terma.json .copilot/hooks/terma.json; do
  case "$(readlink -f "$HOME/$t")" in /nix/store/*) ;; *) result "$t" "FAIL no longer a store link" ;; esac
done
echo "done" >> "$summary"
if grep -q ': FAIL' "$summary"; then
  exit 1
fi
