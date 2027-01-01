# home-manager configuration for the `agent` user (modules/nixos/agent-user.nix).
#
# Deliberately tiny: only what a Multica daemon needs to run agents. Nothing
# from the person's desktop (Hyprland, browsers, calendars, gpg/ssh agents,
# Forgejo/Woodpecker tokens) is imported, so none of it exists for `agent`.
{
  osConfig,
  pkgs,
  ...
}:
{
  imports = [
    # `claude` wrapper and my.claude.package, which multica-claude-node hands
    # to its daemons (MCN_CLAUDE_BIN). orgs.nix only for its option: no orgs
    # are declared here, so no extra Claude profile is created.
    ../../modules/home/orgs.nix
    ../../modules/home/claude-code-profiles.nix
    ../../modules/home/multica-claude-node.nix
  ];

  home = {
    username = "agent";
    homeDirectory = "/home/agent";
    stateVersion = "26.05";

    # Pinned in the store, same release as multica-claude-node's node.yaml.
    # mcn-daemon finds it on PATH (the unit is a login shell), so it never
    # falls back to a binary in anyone's ~/.local/bin.
    packages = [ (pkgs.callPackage ../../pkgs/multica-cli.nix { }) ];
  };

  # The per-machine bot identity (a placeholder until the bot account exists).
  # No signing key: agent commits are unsigned until the bot has its own.
  programs.git = {
    enable = true;
    settings.user = {
      inherit (osConfig.my.agentUser.git) name email;
    };
  };
}
