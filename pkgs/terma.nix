{
  lib,
  stdenvNoCC,
  fetchurl,
  installShellFiles,
  testers,
  termaSources ? builtins.fromJSON (builtins.readFile ../sources.json),
}:
let
  system = stdenvNoCC.hostPlatform.system;
  platform = termaSources.platforms.${system} or (throw "terma: unsupported system ${system}");
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "terma";
  version = termaSources.version;

  src = fetchurl {
    inherit (platform) url hash;
  };

  sourceRoot = ".";
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  dontPatchELF = true;
  dontFixup = stdenvNoCC.hostPlatform.isDarwin;

  nativeBuildInputs = [ installShellFiles ];

  installPhase = ''
    runHook preInstall
    install -Dm755 terma "$out/bin/terma"
    install -Dm644 README.md "$out/share/doc/terma/README.md"
    for doc in LICENSE OFL-Outfit.txt; do
      if [ -f "$doc" ]; then
        install -Dm644 "$doc" "$out/share/doc/terma/$doc"
      fi
    done
    runHook postInstall
  '';

  postInstall = lib.optionalString (stdenvNoCC.buildPlatform.canExecute stdenvNoCC.hostPlatform) ''
    HOME="$TMPDIR" "$out/bin/terma" completion bash > "$TMPDIR/terma.bash"
    HOME="$TMPDIR" "$out/bin/terma" completion zsh > "$TMPDIR/terma.zsh"
    HOME="$TMPDIR" "$out/bin/terma" completion fish > "$TMPDIR/terma.fish"
    installShellCompletion --cmd terma \
      --bash "$TMPDIR/terma.bash" \
      --zsh "$TMPDIR/terma.zsh" \
      --fish "$TMPDIR/terma.fish"
  '';

  passthru.tests.version = testers.testVersion {
    package = finalAttrs.finalPackage;
    command = ''HOME="$TMPDIR" terma version'';
    version = finalAttrs.version;
  };

  meta = {
    description = "Connect coding agents to Terma and stamp the commits they produce";
    homepage = "https://terma.ai/";
    license = [
      lib.licenses.mit
      lib.licenses.ofl
    ];
    mainProgram = "terma";
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames termaSources.platforms;
  };
})
