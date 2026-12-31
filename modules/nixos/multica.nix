# The switch for the pinned Multica CLI in modules/home/multica-cli.nix.
#
# A NixOS option rather than a home-manager one, because the two machines share
# one home config (home/sebastianstupak) and home-manager cannot tell which host
# is evaluating it. The host entry sets this; the home module reads it through
# osConfig, the same way battery.nix reads my.power.
{ lib, ... }:
{
  options.my.multica.cli.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    example = true;
    description = ''
      Install the pinned, sha256-checked Multica CLI to ~/.local/bin/multica.

      Off by default because hestia gets the same binary from chezmoi
      (multica-claude-node). Two owners of one file would fight over it on
      every switch, so only a host whose binary nothing else manages turns
      this on.
    '';
  };
}
