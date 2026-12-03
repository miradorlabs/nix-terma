{
  runCommand,
  file,
  terma,
}:
runCommand "terma-no-wrapper"
  {
    nativeBuildInputs = [ file ];
  }
  ''
    cd ${terma}
    fail() { echo "no-wrapper: $*" >&2; exit 1; }
    entries="$(ls -A bin)"
    [ "$entries" = terma ] || fail "bin holds $entries, want only terma"
    [ -f bin/terma ] && [ ! -L bin/terma ] || fail "bin/terma is not a regular file"
    kind="$(file -b bin/terma)"
    case "$kind" in
      ELF*executable* | Mach-O*executable*) ;;
      *) fail "bin/terma is $kind" ;;
    esac
    [ "$(head -c 2 bin/terma)" != "#!" ] || fail "bin/terma is a script"
    for f in \
      share/bash-completion/completions/terma.bash \
      share/zsh/site-functions/_terma \
      share/fish/vendor_completions.d/terma.fish; do
      [ -s "$f" ] || fail "$f is missing or empty"
    done
    echo "$kind" > "$out"
  ''
