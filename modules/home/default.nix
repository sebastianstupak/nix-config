# Aggregates the reusable home-manager modules. Per-user config (identity, host
# specifics) lives in home/<user>/.
{
  imports = [
    ./shell.nix
    ./cli.nix
    ./terminal.nix
    ./editor.nix
    ./browsers.nix
    ./office.nix
    ./proton.nix
    ./media.nix
    ./music.nix
    ./blender.nix
    ./comms.nix
    ./orgs.nix
    ./org.nix
    ./herdr.nix
    # TEMP(gathr-empty-repo): reads inputs.gathr, which is commented out in
    # flake.nix until that repository has a commit.
    # ./gathr.nix
    ./git.nix
    ./git-hooks.nix
    ./security.nix
    ./dev.nix
    ./claude-code.nix
    ./claude-code-profiles.nix
    ./multica-cli.nix
    ./hyprland.nix
    ./waybar.nix
    ./notifications.nix
    ./battery.nix
    ./multica-claude-node.nix
    ./calendar.nix
    ./mono-icons.nix
  ];

  # Let home-manager manage itself.
  programs.home-manager.enable = true;
}
