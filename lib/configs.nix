{ lib }:
let
  data = builtins.fromJSON (builtins.readFile ../configs.json);

  defaultRelayAddr = "127.0.0.1:43180";

  escapeQuotes = builtins.replaceStrings [ "'" ] [ "'\\''" ];
  shellQuote = s: "'" + escapeQuotes s + "'";

  octet = "(0|[1-9][0-9]{0,2})";
  validRelayAddr =
    addr:
    let
      m = builtins.match "(localhost|\\[::1]|127\\.${octet}\\.${octet}\\.${octet}):([1-9][0-9]{0,4})" addr;
    in
    m != null
    && lib.all (o: o == null || lib.toInt o <= 255) (lib.sublist 1 3 m)
    && lib.toInt (lib.last m) <= 65535;

  isPath = termaPath: lib.hasInfix "/" termaPath || lib.hasInfix "\\" termaPath;

  render =
    template:
    {
      termaPath,
      relayAddr ? defaultRelayAddr,
    }:
    let
      form = if isPath termaPath then "path" else "bare";
      quotedPlaceholder =
        if isPath termaPath then "'/__TERMA_PATH_PLACEHOLDER__'" else "'__TERMA_BARE_PLACEHOLDER__'";
      nestedPlaceholder = escapeQuotes quotedPlaceholder;
      replaceTokens =
        s:
        builtins.replaceStrings
          [
            nestedPlaceholder
            quotedPlaceholder
            "http://${defaultRelayAddr}"
          ]
          [
            (escapeQuotes (shellQuote termaPath))
            (shellQuote termaPath)
            "http://${relayAddr}"
          ]
          s;
      mapStrings =
        v:
        if builtins.isString v then
          replaceTokens v
        else if builtins.isList v then
          map mapStrings v
        else if builtins.isAttrs v then
          lib.mapAttrs (_: mapStrings) v
        else
          v;
    in
    if validRelayAddr relayAddr then
      mapStrings template.${form}
    else
      throw "nix-terma: relayAddr must be a loopback host:port such as 127.0.0.1:43180, not \"${relayAddr}\"";
in
{
  inherit shellQuote validRelayAddr;
  version = data.version;
  mkClaudeSettings = render data.claude;
  mkCodexHooks = render data.codex;
  mkAntigravityHooks = render data.antigravity;
  mkMuseSettings = render data.muse;
  mkCopilotShellBlock =
    shell:
    data.copilotShells.${shell}
      or (throw "nix-terma: no Copilot launcher for ${shell}; want zsh, bash or fish");
}
