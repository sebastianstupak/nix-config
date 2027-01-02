# home-manager template for one agent sandbox (modules/nixos/sandbox-users.nix).
#
# `import ./home/sandbox "<name>"` gives the home-manager module of sandbox
# <name>; every setting comes from my.sandboxes.users.<name>, so a new sandbox
# needs no file of its own.
#
# Deliberately tiny: only what a Multica daemon needs to run agents. Nothing
# from the person's desktop (Hyprland, browsers, calendars, gpg/ssh agents,
# Forgejo/Woodpecker tokens) is imported, so none of it exists in a sandbox.
name:
{
  osConfig,
  pkgs,
  ...
}:
let
  s = osConfig.my.sandboxes.users.${name};
  tmp = "/home/${name}/.cache/tmp";
in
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
    username = name;
    homeDirectory = "/home/${name}";
    stateVersion = "26.05";

    # Pinned in the store, same release as multica-claude-node's node.yaml.
    # mcn-daemon finds it on PATH (the unit is a login shell), so it never
    # falls back to a binary in anyone's ~/.local/bin.
    packages = [ (pkgs.callPackage ../../pkgs/multica-cli.nix { }) ];

    # Scratch files stay in the sandbox's own 0700 directory instead of the
    # shared /tmp, where everything is world-readable by default.
    sessionVariables.TMPDIR = tmp;
  };

  # The same for its user units (the daemons and every run they start).
  systemd.user.sessionVariables.TMPDIR = tmp;

  # Let home-manager write the shells' startup files, so the variables above
  # reach `bash -l` (the mcn-daemon@ units) and zsh (`sudo -iu <name>`).
  programs.bash.enable = true;
  programs.zsh.enable = true;

  my.multicaClaudeNode.daemons = s.multicaDaemons;

  # The sandbox's bot identity (a placeholder until it has its own account).
  # No signing key: sandbox commits are unsigned until the bot has one.
  programs.git = {
    enable = true;
    settings.user = {
      inherit (s.git) name email;
    };
    # keeper git proxy (datadir/infrastructure docs/keeper.md, section Git): keeper
    # links ~/.config/git/config only when it is missing, and home-manager writes
    # it, so include the keeper file instead. It rewrites https://git.datadir.dev/
    # to keeper on 127.0.0.1, which adds the bot token; git never sees it.
    includes =
      if s.keeper && (osConfig.services.keeper.gitProxy.enable or false)
      then [ { path = "/etc/keeper/git-proxy.gitconfig"; } ]
      else [ ];
  };
}
