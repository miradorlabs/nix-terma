{
  lib,
  runCommand,
  jq,
}:
{
  terma,
  termaPath,
  relayAddr,
}:
runCommand "terma-declarative-configs"
  {
    nativeBuildInputs = [ jq ];
  }
  ''
    HOME="$TMPDIR" ${lib.getExe' terma "terma"} setup --print-config \
      --harness pi,omp,grok,copilot \
      --terma=${lib.escapeShellArg termaPath} \
      --relay-addr=${lib.escapeShellArg relayAddr} \
      -o json > printed.json
    for target in \
      .pi/agent/extensions/terma.ts \
      .omp/agent/extensions/terma-omp.ts \
      .grok/hooks/terma.json \
      .copilot/hooks/terma.json; do
      count=$(jq --arg t "~/$target" '[.[] | .files[] | select(.merge == false and .target == $t)] | length' printed.json)
      if [ "$count" != 1 ]; then
        echo "terma printed $count files for ~/$target, want 1" >&2
        exit 1
      fi
      mkdir -p "$out/$(dirname "$target")"
      jq -erj --arg t "~/$target" '.[] | .files[] | select(.merge == false and .target == $t) | .content' printed.json > "$out/$target"
    done
    extra=$(jq -r '[.[] | .files[] | select(.merge == false) | .target] - ["~/.pi/agent/extensions/terma.ts","~/.omp/agent/extensions/terma-omp.ts","~/.grok/hooks/terma.json","~/.copilot/hooks/terma.json"] | join(" ")' printed.json)
    if [ -n "$extra" ]; then
      echo "terma printed drop-ins nix-terma does not install: $extra" >&2
      exit 1
    fi
  ''
