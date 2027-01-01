# The Multica CLI for the `agent` user (modules/nixos/agent-user.nix), pinned
# in the store instead of the person's hand-installed ~/.local/bin/multica, so
# the agent's daemon never runs a binary from another user's home.
#
# Same release and sha256 as multica-claude-node's home/.chezmoidata/node.yaml
# (`multica.cli`), which is the pin every other node installs. The flake check
# `multica-cli-pin` fails when the two drift apart: bump both together.
{
  lib,
  stdenvNoCC,
  fetchurl,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "multica-cli";
  version = "0.19.1";

  src = fetchurl {
    url = "https://github.com/multica-ai/multica/releases/download/v${finalAttrs.version}/multica-cli-${finalAttrs.version}-linux-amd64.tar.gz";
    # node.yaml multica.cli.sha256.linux-amd64 (hex, as the release publishes it).
    sha256 = "f66812179473df44f1bddf176b017cf3c2874bd5f32cb2d10c14399b436ac225";
  };

  sourceRoot = ".";
  dontConfigure = true;
  dontBuild = true;

  # A static Go binary: nothing to patch.
  installPhase = ''
    runHook preInstall
    install -Dm0755 "$(find . -type f -name multica | head -1)" $out/bin/multica
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    $out/bin/multica version | grep -q ${lib.escapeShellArg finalAttrs.version}
  '';

  meta = {
    description = "Multica CLI and agent daemon";
    homepage = "https://github.com/multica-ai/multica";
    platforms = [ "x86_64-linux" ];
    mainProgram = "multica";
  };
})
