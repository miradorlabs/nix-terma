#!/usr/bin/env bash
set -euo pipefail

TERMA_CLI="${TERMA_CLI:?set TERMA_CLI to a terma-cli checkout}"
NIX_TERMA_SRC="${NIX_TERMA_SRC:-$(cd "$(dirname "$0")/.." && pwd)}"
WORK="${WORK:-$HOME/qa-nix-terma}"
TAG="${TAG:-v0.4.0}"
PORT="${PORT:-18471}"
API_PORT="${API_PORT:-18472}"
LOGS="$WORK/logs"
NIX_TERMA="$WORK/nix-terma"
DIST="$WORK/terma-cli/dist"
NIXOPTS=(--option allow-import-from-derivation false)
CANARY=ter_srv_CANARY_QA_SECRET

mkdir -p "$LOGS"
export GOTOOLCHAIN="${GOTOOLCHAIN:-go1.27.4}"
GOBIN_DIR="$(go env GOROOT)/bin"
export PATH="$GOBIN_DIR:$PATH"
FISH_PATH_LINE="fish_add_path --move --prepend \"\$HOME/.local/bin\""
HARNESSES=claude,codex,grok,antigravity,copilot,pi,omp,muse

say() { printf '\n=== %s\n' "$*"; }
fail() { echo "QA FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
copy_tracked() {
  local src=$1 dst=$2
  mkdir -p "$dst"
  if git -C "$src" rev-parse --git-dir > /dev/null 2>&1; then
    (cd "$src" && git ls-files -z | rsync -a --from0 --files-from=- ./ "$dst/")
  else
    rsync -a --exclude .git --exclude dist --exclude result "$src/" "$dst/"
  fi
}

disposable_home() {
  [ "${TERMA_QA_DISPOSABLE_HOME:-}" = 1 ] ||
    fail "this phase moves $HOME's dotfiles aside and replaces agent files there: run it only in a throwaway sandbox, with TERMA_QA_DISPOSABLE_HOME=1"
}

expect_ok() {
  local what=$1
  shift
  "$@" || fail "$what"
  pass "$what"
}

phase_release() {
  say "build the release archives with GoReleaser"
  rm -rf "$WORK/terma-cli"
  mkdir -p "$WORK/terma-cli"
  copy_tracked "$TERMA_CLI" "$WORK/terma-cli"
  cd "$WORK/terma-cli"
  git init -q
  git remote add origin https://github.com/miradorlabs/terma-cli.git
  git config user.name qa
  git config user.email qa@local
  git add -A
  git commit -qm qa
  git tag "$TAG"
  go run github.com/goreleaser/goreleaser/v2@latest --version | tee "$LOGS/goreleaser-version.txt"
  HOMEBREW_TAP_TOKEN=dry-run go run github.com/goreleaser/goreleaser/v2@latest release --clean \
    --skip=publish,validate,announce,before,sign > "$LOGS/goreleaser.txt" 2>&1 || {
    tail -40 "$LOGS/goreleaser.txt"
    fail "goreleaser"
  }
  for a in terma_Linux_x86_64 terma_Linux_arm64 terma_Darwin_x86_64 terma_Darwin_arm64; do
    [ -s "$DIST/$a.tar.gz" ] || fail "no $a.tar.gz"
  done
  pass "4 archives and checksums.txt"
  cat "$DIST/checksums.txt"

  say "serve the archives on loopback"
  mkdir -p "$WORK/www/miradorlabs/terma-cli/releases/download"
  ln -sfn "$DIST" "$WORK/www/miradorlabs/terma-cli/releases/download/$TAG"
  if ! curl -fsS -o /dev/null "http://127.0.0.1:$PORT/miradorlabs/terma-cli/releases/download/$TAG/checksums.txt" 2>/dev/null; then
    (cd "$WORK/www" && setsid nohup python3 -m http.server "$PORT" --bind 127.0.0.1 > "$LOGS/http.txt" 2>&1 &)
    for _ in $(seq 1 50); do
      curl -fsS -o /dev/null "http://127.0.0.1:$PORT/miradorlabs/terma-cli/releases/download/$TAG/checksums.txt" 2>/dev/null && break
      sleep 0.2
    done
  fi
  expect_ok "archives served on 127.0.0.1:$PORT" curl -fsS -o /dev/null "http://127.0.0.1:$PORT/miradorlabs/terma-cli/releases/download/$TAG/terma_Linux_x86_64.tar.gz"

  say "scratch nix-terma with loopback sources"
  rm -rf "$NIX_TERMA"
  mkdir -p "$NIX_TERMA"
  copy_tracked "$NIX_TERMA_SRC" "$NIX_TERMA"
  (cd "$WORK/terma-cli" && go run ./scripts/nixsources -tag "$TAG" -checksums dist/checksums.txt -dist dist \
    -base-url "http://127.0.0.1:$PORT/miradorlabs/terma-cli/releases/download" -out "$NIX_TERMA/sources.json")
  cat "$NIX_TERMA/sources.json"
  mkdir -p "$WORK/bin"
  tar -xzf "$DIST/terma_Linux_x86_64.tar.gz" -C "$WORK/bin" terma
  "$NIX_TERMA/scripts/generate-configs.sh" "$WORK/bin/terma" "$NIX_TERMA/configs.json"
  jq -c '{version, keys: keys}' "$NIX_TERMA/configs.json"
  cd "$NIX_TERMA"
  git init -q
  git config user.name qa
  git config user.email qa@local
  git add -A
  git commit -qm "qa: $TAG from loopback"
  pass "scratch nix-terma at $(git rev-parse --short HEAD)"
}

phase_sync() {
  local tmp="$WORK/sync-src"
  rm -rf "$tmp"
  copy_tracked "$NIX_TERMA_SRC" "$tmp"
  rsync -a --exclude sources.json --exclude configs.json --exclude tests/flake.lock "$tmp/" "$NIX_TERMA/"
  cd "$NIX_TERMA"
  git add -A
  git commit -qm "qa: sync" || true
  pass "synced scratch nix-terma at $(git rev-parse --short HEAD)"
}

trust_table() {
  awk '/^\[hooks\.state\."/ { k = $0; sub(/^\[hooks\.state\."/, "", k); sub(/"\]$/, "", k) } /^trusted_hash/ { print k, $3 }' "$HOME/.codex/config.toml" | sort
}

lock_is_portable() {
  jq -e '[.nodes[] | .locked.path? // empty | select(startswith("/"))] | length == 0' "$1" > /dev/null
}

phase_flake() {
  cd "$NIX_TERMA"
  local flake="git+file://$NIX_TERMA"

  say "tests/flake.lock holds no absolute path"
  jq -c '[.nodes | to_entries[] | {(.key): .value.locked}] | add' tests/flake.lock
  expect_ok "tests/flake.lock is portable" lock_is_portable tests/flake.lock
  echo '{"nodes":{"bad":{"locked":{"path":"/tmp/abs"}}}}' > "$WORK/bad-lock.json"
  if lock_is_portable "$WORK/bad-lock.json"; then fail "the portability check passes an absolute path"; fi
  pass "the portability check rejects an absolute path"
  expect_ok "root flake.lock has no home-manager" jq -e '.nodes | has("home-manager") | not' flake.lock

  say "nix flake check"
  expect_ok "nix flake check" nix flake check "$flake" "${NIXOPTS[@]}" -L

  say "drvPath on 4 systems"
  for sys in x86_64-linux aarch64-linux aarch64-darwin x86_64-darwin; do
    local drv
    drv="$(nix eval --raw "$flake#packages.$sys.default.drvPath" "${NIXOPTS[@]}")" || fail "drvPath $sys"
    pass "drvPath $sys $drv"
  done

  say "the tests lock regenerates without an absolute path"
  nix flake lock "$flake?dir=tests" --output-lock-file "$WORK/relock.json" "${NIXOPTS[@]}"
  expect_ok "a fresh tests lock is portable" lock_is_portable "$WORK/relock.json"
  expect_ok "a fresh tests lock keeps nix-terma relative" jq -e '.nodes["nix-terma"].locked == {"path": "..", "type": "path"}' "$WORK/relock.json"

  say "Home Manager checks"
  expect_ok "tests flake check" nix flake check "$flake?dir=tests" --override-input nix-terma "$flake" \
    --no-write-lock-file "${NIXOPTS[@]}" -L

  say "an invalid Home Manager config fails"
  cat > "$WORK/invalid.nix" <<EOF
let
  tests = builtins.getFlake "$flake?dir=tests";
  hm = tests.inputs.home-manager;
  pkgs = tests.inputs.nixpkgs.legacyPackages.x86_64-linux;
in
(hm.lib.homeManagerConfiguration {
  inherit pkgs;
  modules = [
    tests.inputs.nix-terma.homeManagerModules.default
    {
      home = { username = "test"; homeDirectory = "/home/test"; stateVersion = "25.11"; };
      programs.terma = { enable = true; termaPath = "./terma"; };
    }
  ];
}).activationPackage.drvPath
EOF
  set +e
  nix eval --impure --raw --override-input nix-terma "$flake" --file "$WORK/invalid.nix" "${NIXOPTS[@]}" > "$WORK/invalid.out" 2> "$WORK/invalid.err"
  local code=$?
  set -e
  tail -5 "$WORK/invalid.err"
  [ "$code" -ne 0 ] || fail "an invalid termaPath evaluated"
  grep -qF "programs.terma.termaPath must be a name on PATH or an absolute path" "$WORK/invalid.err" || fail "no termaPath diagnostic"
  pass "invalid termaPath exits $code with the diagnostic"

  say "build the package"
  nix build "$flake#default" --out-link "$WORK/terma-pkg" "${NIXOPTS[@]}"
  local bin
  bin="$(readlink -f "$WORK/terma-pkg/bin/terma")"
  file "$bin"
  file "$bin" | grep -q "ELF 64-bit.*statically linked" || fail "bin/terma is not a static ELF"
  [ "$(ls -A "$WORK/terma-pkg/bin")" = terma ] || fail "bin holds more than terma"
  if grep -q "makeWrapper\|terma-wrapped" "$bin" 2>/dev/null; then fail "bin/terma is wrapped"; fi
  for f in share/bash-completion/completions/terma.bash share/zsh/site-functions/_terma share/fish/vendor_completions.d/terma.fish; do
    [ -s "$WORK/terma-pkg/$f" ] || fail "$f missing"
    echo "$f $(wc -c < "$WORK/terma-pkg/$f") bytes"
  done
  "$bin" version
  pass "static ELF, no wrapper, 3 completions"
}


SYS=x86_64-linux
TESTS_FLAKE() { echo "git+file://$NIX_TERMA?dir=tests"; }
OVER=(--override-input nix-terma "git+file://$NIX_TERMA" --no-write-lock-file --option allow-import-from-derivation false)
qa_info() {
  TERMA_QA_USER="$(id -un)" TERMA_QA_HOME="$HOME" nix eval --impure --raw "$(TESTS_FLAKE)#qa.$SYS.gen$1.$2" "${OVER[@]}"
}
activate() {
  local gen=$1 attr=qa-activation
  [ "$gen" = 1 ] || attr="qa-activation-$gen"
  TERMA_QA_USER="$(id -un)" TERMA_QA_HOME="$HOME" nix build --impure "$(TESTS_FLAKE)#packages.$SYS.$attr" "${OVER[@]}" --out-link "$WORK/hm-gen-$gen"
  "$WORK/hm-gen-$gen/activate"
}

store_link() {
  local path=$1 target
  [ -L "$path" ] || fail "$path is not a symlink"
  target="$(readlink -f "$path")"
  case "$target" in /nix/store/*) ;; *) fail "$path resolves to $target, outside /nix/store" ;; esac
  [ -f "$target" ] || fail "$path resolves to $target, not a regular file"
  [ ! -w "$target" ] || fail "$target is writable"
  echo "  $path -> $target ($(stat -c %a "$target"))"
}

not_store() {
  local path=$1
  [ -e "$path" ] || fail "$path does not exist"
  case "$(readlink -f "$path")" in /nix/store/*) fail "$path is in /nix/store" ;; esac
  [ -w "$path" ] || fail "$path is not writable"
  echo "  $path is a writable file ($(stat -c %a "$path"))"
}

start_gateway() {
  mkdir -p "$WORK/gateway"
  cat > "$WORK/gateway/fake.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse
LOG = sys.argv[2]
ORG = "11111111-1111-4111-8111-111111111111"
PROJECT = "proj_nixqa"
POLICY = {"policy": {"version": "1.0", "terma": {"capture": {"exclude_prompts": False, "exclude_tool_content": False}, "global": {}}}, "revision": 1, "updated_at": "2026-12-01T12:00:00Z"}
class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def reply(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def any(self):
        u = urlparse(self.path)
        n = int(self.headers.get("Content-Length") or 0)
        if n:
            self.rfile.read(n)
        with open(LOG, "a") as f:
            f.write(json.dumps({"m": self.command, "path": u.path, "auth": (self.headers.get("Authorization") or "")[:15]}) + "\n")
        if u.path in ("/v1/logs", "/v1/traces", "/v1/metrics"):
            return self.reply(200, {})
        if u.path == "/v1/whoami":
            return self.reply(200, {"organization_id": ORG, "project_id": PROJECT, "auth_type": "server_key", "permissions": {"read": False, "write": False, "ingest": True}})
        if u.path == "/v1/policy":
            return self.reply(200, POLICY)
        return self.reply(404, {"error": {"code": "NOT_FOUND", "message": "not found"}})
    do_GET = do_POST = do_PUT = do_DELETE = any
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
  if ! curl -s -o /dev/null "http://127.0.0.1:$API_PORT/"; then
    (setsid nohup python3 "$WORK/gateway/fake.py" "$API_PORT" "$WORK/gateway/requests.jsonl" > "$WORK/gateway/out.txt" 2>&1 &)
    for _ in $(seq 1 50); do
      curl -s -o /dev/null "http://127.0.0.1:$API_PORT/" && break
      sleep 0.2
    done
  fi
  export TERMA_ENV=dev
  export TERMA_AUTH_URL="http://127.0.0.1:$API_PORT" TERMA_API_URL="http://127.0.0.1:$API_PORT"
  export TERMA_APP_URL="http://127.0.0.1:$API_PORT" TERMA_OTLP_URL="http://127.0.0.1:$API_PORT"
  export TERMA_NO_UPDATE_CHECK=1
  unset TERMA_API_KEY
}

make_stubs() {
  STUB_BIN="$WORK/stub-bin"
  mkdir -p "$STUB_BIN"
  stub() { printf '#!/bin/sh\necho "%s"\n' "$2" > "$STUB_BIN/$1"; chmod +x "$STUB_BIN/$1"; }
  stub claude "2.1.90 (Claude Code)"
  stub codex "codex-cli 0.130.0"
  stub grok "grok 1.2.0"
  stub agy "1.3.0"
  stub copilot "GitHub Copilot CLI 1.0.118"
  stub pi "1.6.1"
  stub omp "omp 19.1.1"
  stub muse "1.4.25"
}

seed_home() {
  say "move /etc/skel dotfiles aside and seed curl-installed files"
  mkdir -p "$WORK/skel-aside"
  for f in .bashrc .profile .bash_profile .zshrc; do
    if [ -e "$HOME/$f" ] && [ ! -L "$HOME/$f" ]; then mv "$HOME/$f" "$WORK/skel-aside/$f"; fi
  done
  for t in .pi/agent/extensions/terma.ts .omp/agent/extensions/terma-omp.ts .grok/hooks/terma.json .copilot/hooks/terma.json; do
    mkdir -p "$HOME/$(dirname "$t")"
    echo "// installed by an older curl | bash terma" > "$HOME/$t"
  done
  mkdir -p "$HOME/.config/fish/conf.d"
  printf '%s\n' "$FISH_PATH_LINE" '# user custom fish line' > "$HOME/.config/fish/conf.d/terma.fish"
  cp "$HOME/.config/fish/conf.d/terma.fish" "$WORK/terma.fish.seeded"
}

check_gen1_files() {
  say "generation 1: every declarative file is a read-only /nix/store file"
  store_link "$PROFILE_BIN"
  file -L "$PROFILE_BIN" | grep -q "ELF 64-bit.*statically linked" || fail "$PROFILE_BIN is not the static terma"
  for t in .claude/settings.json .codex/hooks.json .grok/hooks/terma.json .gemini/config/hooks.json .copilot/hooks/terma.json \
    .pi/agent/extensions/terma.ts .omp/agent/extensions/terma-omp.ts .config/muse/settings.json .bashrc .config/fish/config.fish; do
    store_link "$HOME/$t"
  done
  store_link "$ZSH_DOTDIR/.zshrc"
  for t in .pi/agent/extensions/terma.ts .omp/agent/extensions/terma-omp.ts .grok/hooks/terma.json .copilot/hooks/terma.json; do
    grep -q "older curl" "$HOME/$t" && fail "$t still holds the curl-installed copy"
  done
  pass "the 4 curl-installed drop-ins were replaced (force = true)"
  local c="$HOME/.claude/settings.json"
  jq -e '.env.MY_CUSTOM == "1" and .statusLine.command == "echo custom-sl" and (.otelHeadersHelper | test("relay auth-header --json"))' "$c" > /dev/null || fail "Claude settings lost a key"
  jq -e '[.hooks.PostToolUse[].hooks[].command] | any(. == "echo mine") and any(test("post-tool-use"))' "$c" > /dev/null || fail "Claude PostToolUse"
  pass "Claude settings: user env, statusLine and hook kept beside Terma's"
  jq -e '.hooks.hooks == null and ([.hooks.PostToolUse[].hooks[].command] | any(. == "echo mine") and any(test("codex-post-tool-use")))' "$HOME/.codex/hooks.json" > /dev/null || fail "Codex hooks.json"
  pass "Codex hooks.json: user and Terma PostToolUse at the top level"
  jq -e '.terma.PreInvocation | length == 1' "$HOME/.gemini/config/hooks.json" > /dev/null || fail "Antigravity hooks.json"
  jq -e '.schema_version == 1 and (.hooks | length == 6)' "$HOME/.config/muse/settings.json" > /dev/null || fail "Muse settings.json"
  for f in "$ZSH_DOTDIR/.zshrc" "$HOME/.bashrc" "$HOME/.config/fish/config.fish"; do
    grep -qF "terma launch copilot" "$f" || fail "no Copilot launcher in $f"
  done
  fish -n "$HOME/.config/fish/config.fish" || fail "config.fish does not parse"
  zsh -n "$ZSH_DOTDIR/.zshrc" || fail ".zshrc does not parse"
  bash -n "$HOME/.bashrc" || fail ".bashrc does not parse"
  cmp -s "$HOME/.config/fish/conf.d/terma.fish" "$WORK/terma.fish.seeded" || fail "conf.d/terma.fish changed"
  [ ! -L "$HOME/.config/fish/conf.d/terma.fish" ] || fail "conf.d/terma.fish became a symlink"
  pass "launchers in .zshrc (dotDir), .bashrc and config.fish; conf.d/terma.fish untouched"
}

phase_activate() {
  disposable_home
  say "generation 1"
  make_stubs
  seed_home
  activate 1
  PROFILE_DIR="$(qa_info 1 profileDirectory)"
  ZSH_DOTDIR="$(qa_info 1 zshDotDir)"
  PROFILE_BIN="$PROFILE_DIR/bin/terma"
  [ "$(qa_info 1 termaPath)" = "$PROFILE_BIN" ] || fail "termaPath is $(qa_info 1 termaPath)"
  echo "profile $PROFILE_DIR, zsh dotDir $ZSH_DOTDIR"
  export PATH="$PROFILE_DIR/bin:$STUB_BIN:$PATH" SHELL=/bin/bash ZDOTDIR="$ZSH_DOTDIR"
  check_gen1_files
  jq -n --arg p "$PROFILE_DIR" --arg z "$ZSH_DOTDIR" --arg s "$STUB_BIN" '{profile: $p, zsh: $z, stubs: $s}' > "$WORK/activate.json"
}

load_env() {
  PROFILE_DIR="$(jq -r .profile "$WORK/activate.json")"
  ZSH_DOTDIR="$(jq -r .zsh "$WORK/activate.json")"
  STUB_BIN="$(jq -r .stubs "$WORK/activate.json")"
  PROFILE_BIN="$PROFILE_DIR/bin/terma"
  export PATH="$PROFILE_DIR/bin:$STUB_BIN:$PATH" SHELL=/bin/bash ZDOTDIR="$ZSH_DOTDIR"
}

setup_all() {
  local addr=${1:-} out
  local args=(setup --no-browser --yes --insecure-storage --relay-service off --harness "$HARNESSES")
  [ -z "$addr" ] || args+=(--relay-addr "$addr")
  set +e
  out="$(TERMA_API_KEY="$CANARY" "$PROFILE_BIN" "${args[@]}" 2>&1)"
  local code=$?
  set -e
  echo "$out"
  [ "$code" = 0 ] || fail "setup exited $code"
  if grep -n "/nix/store" <<<"$out"; then fail "setup named a /nix/store path"; fi
}

phase_lifecycle() {
  disposable_home
  load_env
  start_gateway

  say "terma setup, all 8 agents, against the read-only Home Manager files"
  setup_all
  pass "setup exit 0, no /nix/store warning"
  local token_file="$HOME/.local/state/terma/relay/token"
  not_store "$token_file"
  [ "$(stat -c %a "$token_file")" = 600 ] || fail "token mode $(stat -c %a "$token_file")"
  for f in .codex/config.toml .grok/config.toml .omp/agent/.env; do not_store "$HOME/$f"; done
  grep -q '^model = "o4-mini"' "$HOME/.codex/config.toml" || fail "config.toml lost model"
  grep -q '^\[otel' "$HOME/.codex/config.toml" || fail "config.toml has no [otel]"
  grep -q 'hooks.state' "$HOME/.codex/config.toml" || fail "config.toml has no [hooks.state]"
  grep -c 'trusted_hash' "$HOME/.codex/config.toml" | sed 's/^/  trusted hooks: /'
  jq -e '.statusLine.command == "echo custom-sl"' "$HOME/.claude/settings.json" > /dev/null || fail "the user's statusLine changed"
  for t in .claude/settings.json .codex/hooks.json .grok/hooks/terma.json .gemini/config/hooks.json .copilot/hooks/terma.json .pi/agent/extensions/terma.ts .omp/agent/extensions/terma-omp.ts .config/muse/settings.json; do
    store_link "$HOME/$t" > /dev/null
  done
  pass "writable secret files written; read-only files left as Home Manager made them"
  trust_table > "$WORK/trust-1.txt"
  cat "$WORK/trust-1.txt"

  say "relay auth-header while signed in"
  local token got
  token="$(cat "$token_file")"
  got="$("$PROFILE_BIN" relay auth-header --json)"
  [ "$got" = "{\"Authorization\":\"Bearer $token\"}" ] || fail "auth-header printed something else"
  pass "auth-header prints the live token"

  say "secret scan of everything Home Manager generated"
  local hits=0 p
  for p in $(nix-store -qR "$WORK/hm-gen-1"); do
    case "$p" in *-terma-0.4.0) continue ;; esac
    if grep -rlF -e "$CANARY" -e "$token" "$p" 2>/dev/null; then hits=$((hits + 1)); fi
  done
  [ "$hits" = 0 ] || fail "$hits store paths hold a secret"
  pass "0 matches for the server key or relay token in $(nix-store -qR "$WORK/hm-gen-1" | wc -l) store paths"

  say "relay setup for the exporter agents"
  expect_ok "relay setup" "$PROFILE_BIN" relay setup --no-start --harness claude,codex,grok,copilot,pi,omp

  say "doctor under bash"
  local d
  set +e
  d="$(SHELL=/bin/bash "$PROFILE_BIN" doctor 2>&1)"
  set -e
  echo "$d" > "$LOGS/doctor-bash.txt"
  echo "$d"
  grep -qi "updates.*through Nix (update through your Nix configuration)" <<<"$d" || fail "doctor did not say updates go through Nix"
  if grep -n "/nix/store" <<<"$d"; then fail "doctor named a /nix/store path"; fi
  pass "doctor: updates through Nix, no /nix/store path"

  say "doctor under zsh"
  set +e
  d="$(SHELL=/usr/bin/zsh ZDOTDIR="$ZSH_DOTDIR" "$PROFILE_BIN" doctor 2>&1)"
  set -e
  echo "$d" > "$LOGS/doctor-zsh.txt"
  grep -i "copilot\|launch" <<<"$d" || true

  say "doctor under fish, then setup adds its block to conf.d/terma.fish"
  set +e
  d="$(SHELL=/usr/bin/fish "$PROFILE_BIN" doctor 2>&1)"
  set -e
  echo "$d" > "$LOGS/doctor-fish-before.txt"
  grep -i "copilot\|launch" <<<"$d" || true
  SHELL=/usr/bin/fish setup_all > "$LOGS/setup-fish.txt"
  grep -qF "$FISH_PATH_LINE" "$HOME/.config/fish/conf.d/terma.fish" || fail "fish_add_path lost"
  grep -qF '# user custom fish line' "$HOME/.config/fish/conf.d/terma.fish" || fail "user fish line lost"
  grep -qF 'terma launch copilot' "$HOME/.config/fish/conf.d/terma.fish" || fail "setup added no fish launcher"
  fish -n "$HOME/.config/fish/conf.d/terma.fish" || fail "conf.d/terma.fish does not parse"
  set +e
  d="$(SHELL=/usr/bin/fish "$PROFILE_BIN" doctor 2>&1)"
  set -e
  echo "$d" > "$LOGS/doctor-fish-after.txt"
  grep -i "copilot\|launch" <<<"$d" || true
  pass "fish: setup appended its guarded block, user lines kept"

  say "generation 2: a user Codex hook ahead of Terma's"
  activate 2
  grep -q '^model = "o4-mini"' "$HOME/.codex/config.toml" || fail "generation 2 lost model"
  grep -q '^\[otel' "$HOME/.codex/config.toml" || fail "generation 2 lost [otel]"
  jq -r '.hooks.PostToolUse[0].hooks[0].command' "$HOME/.codex/hooks.json" | grep -q ahead-of-terma || fail "the new hook is not first"
  expect_ok "update --refresh" "$PROFILE_BIN" update --refresh
  trust_table > "$WORK/trust-2.txt"
  cat "$WORK/trust-2.txt"
  diff "$WORK/trust-1.txt" "$WORK/trust-2.txt" || true
  grep -q 'hooks.json:post_tool_use:2:0 "sha256:[0-9a-f]\{64\}"' "$WORK/trust-2.txt" || fail "Terma's moved PostToolUse hook is not trusted at index 2"
  if grep -q 'hooks.json:post_tool_use:1:0 ' "$WORK/trust-2.txt"; then fail "index 1, now the user's hook, is still trusted as Terma's"; fi
  [ "$(grep -c . "$WORK/trust-2.txt")" = 9 ] || fail "want 9 trusted hooks after the reorder"
  pass "trust moved with the hook: post_tool_use 1:0 -> 2:0, 9 hooks trusted"

  say "TestANixInstallIsUpdatedThroughNix"
  (cd "$WORK/terma-cli" && TERMA_ENV=dev go test ./internal/cli/ -run '^TestANixInstallIsUpdatedThroughNix$' -count=1 -v) > "$LOGS/nix-update-test.txt" 2>&1 || { cat "$LOGS/nix-update-test.txt"; fail "nix update test"; }
  grep -q -- "--- PASS: TestANixInstallIsUpdatedThroughNix" "$LOGS/nix-update-test.txt" || fail "the test did not run"
  pass "TestANixInstallIsUpdatedThroughNix ran and passed"

  say "teardown --sign-out"
  token="$(cat "$token_file")"
  expect_ok "teardown" "$PROFILE_BIN" teardown --yes --sign-out
  [ ! -s "$token_file" ] || fail "the relay token is still live"
  for f in .codex/config.toml .grok/config.toml .omp/agent/.env; do
    if [ -e "$HOME/$f" ] && grep -qF "$token" "$HOME/$f"; then fail "$f still holds the relay token"; fi
    if [ -e "$HOME/$f" ] && grep -qi "127.0.0.1:43180" "$HOME/$f"; then fail "$f still points at the relay"; fi
  done
  grep -q '^model = "o4-mini"' "$HOME/.codex/config.toml" || fail "teardown dropped the user's Codex model"
  pass "teardown took the relay token and endpoint out of config.toml, grok config.toml and .env; model kept"
  for t in .claude/settings.json .codex/hooks.json .grok/hooks/terma.json .copilot/hooks/terma.json .pi/agent/extensions/terma.ts .omp/agent/extensions/terma-omp.ts; do
    store_link "$HOME/$t" > /dev/null
  done
  got="$("$PROFILE_BIN" relay auth-header --json)"
  [ "$got" = "{}" ] || fail "auth-header after teardown printed $got"
  pass "teardown left the Home Manager files; auth-header prints {}"

  say "generation 3: bare terma and relay 127.0.0.1:43199"
  activate 3
  grep -qF "command -v 'terma'" "$HOME/.claude/settings.json" || fail "generation 3 Claude hooks are not bare"
  jq -e '.env.OTEL_EXPORTER_OTLP_ENDPOINT == "http://127.0.0.1:43199"' "$HOME/.claude/settings.json" > /dev/null || fail "generation 3 endpoint"
  grep -qF '"hookCommand":["terma","hook"]' "$HOME/.pi/agent/extensions/terma.ts" || fail "generation 3 Pi extension"
  grep -qF '127.0.0.1:43199' "$HOME/.pi/agent/extensions/terma.ts" || fail "generation 3 Pi endpoint"
  setup_all 127.0.0.1:43199
  set +e
  d="$("$PROFILE_BIN" doctor 2>&1)"
  set -e
  echo "$d" > "$LOGS/doctor-gen3.txt"
  echo "$d"
  if grep -n "/nix/store" <<<"$d"; then fail "doctor named a /nix/store path"; fi
  pass "generation 3 setup and doctor"
}

case "${1:-all}" in
  release) phase_release ;;
  sync) phase_sync ;;
  flake) phase_flake ;;
  activate) phase_activate ;;
  lifecycle) phase_lifecycle ;;
  agents) disposable_home && "$(dirname "$0")/qa-real-agents.sh" ;;
  all)
    phase_release
    phase_flake
    phase_activate
    phase_lifecycle
    "$(dirname "$0")/qa-real-agents.sh"
    ;;
  *) fail "unknown phase $1" ;;
esac
