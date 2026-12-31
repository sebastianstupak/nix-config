# The Multica CLI at ~/.local/bin/multica, from one pinned, hash-checked
# GitHub release instead of a hand install.
#
# Inert until the host sets `my.multica.cli.enable` (modules/nixos/multica.nix);
# only zagreus does, because hestia's copy comes from chezmoi.
#
# Copied as a regular file, not linked into the store. The agent daemons run
# `$HOME/.local/bin/multica` by its full path and, every 10 minutes while
# idle, run `--version` on it and re-exec when the version changed. That is
# proven for a replaced file; whether it follows a symlink home-manager swaps is
# not, so this keeps the behaviour the daemons already have.
{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  # Keep the same as `multica.cli` in multica-claude-node
  # home/.chezmoidata/node.yaml, which pins hestia's copy. GitHub CI cannot
  # reach that repository, so nothing checks the two agree.
  version = "0.19.0";

  # The release asset is a statically linked Go binary: unpack and copy, no
  # patchelf. fetchurl fails the build when the hash differs.
  multica = pkgs.stdenvNoCC.mkDerivation {
    pname = "multica-cli";
    inherit version;
    src = pkgs.fetchurl {
      url = "https://github.com/multica-ai/multica/releases/download/v${version}/multica-cli-${version}-linux-amd64.tar.gz";
      sha256 = "a15ba9d46ad681005b64e89d897d2938aaed67f02064ec327392e3cbb279b88f";
    };
    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    installPhase = ''
      runHook preInstall
      install -Dm755 multica $out/bin/multica
      runHook postInstall
    '';
    meta = {
      description = "Multica CLI and agent daemon";
      homepage = "https://github.com/multica-ai/multica";
      platforms = [ "x86_64-linux" ];
      mainProgram = "multica";
    };
  };
in
{
  options.my.multica.cli.package = lib.mkOption {
    type = lib.types.package;
    default = multica;
    readOnly = true;
    description = "The pinned Multica CLI that activation copies to ~/.local/bin.";
  };

  config = lib.mkIf osConfig.my.multica.cli.enable {
    # Write to a temp file next to the target, prove it runs, then rename: the
    # rename is atomic on one filesystem, so a daemon re-exec never sees a
    # half-written binary. A matching version already in place is left alone.
    home.activation.multicaCli = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      multicaBin="$HOME/.local/bin/multica"
      # Captured, not piped into grep -q: activation runs with pipefail, and a
      # reader that quits early would fail the pipeline on SIGPIPE.
      multicaIsPin() {
        case "$("$1" version 2>/dev/null || true)" in
          ${lib.escapeShellArg "multica ${version} "}*) return 0 ;;
          *) return 1 ;;
        esac
      }
      if [ -f "$multicaBin" ] && [ ! -L "$multicaBin" ] && multicaIsPin "$multicaBin"; then
        verboseEcho "multica ${version} already installed"
      else
        mkdir -p "$HOME/.local/bin"
        multicaTmp="$(mktemp "$HOME/.local/bin/.multica.XXXXXX")"
        if cp ${config.my.multica.cli.package}/bin/multica "$multicaTmp" \
          && chmod 0755 "$multicaTmp" \
          && multicaIsPin "$multicaTmp"; then
          run mv -f "$multicaTmp" "$multicaBin"
        else
          echo "multica: the pinned binary did not run as ${version}; ~/.local/bin/multica left as is" >&2
        fi
        # Gone after the rename; on failure or a dry run, never left behind.
        rm -f "$multicaTmp"
      fi
    '';
  };
}
