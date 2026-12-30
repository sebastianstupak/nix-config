# A separate Linux account for the nettify work tree, so nothing running in it
# can read the rest of this machine.
#
# Why a user and not a sandbox: the nettify tree runs unattended agents (the
# Multica daemon, the Claude Remote Control server, the PR auto-approver) in
# bypass-permissions mode. As the same user they could read ~/dev/<other org>,
# ~/.ssh, the sops age key and the other Claude profiles. Claude permission
# deny rules only cover Claude's own tools, not shell commands, and the Bash
# sandbox would also cut network access the tree needs (git push, installs,
# Remote Control). A Unix user boundary covers every process at once.
#
# Imported by hosts/zagreus only, because the tree lives on that machine.
# Moving the data across is manual and one-off: ../../docs/NETTIFY-USER.md.
{ pkgs, ... }:
{
  # Its own primary group, not `users`, so files it creates are not
  # group-shared with the personal account.
  users.groups.nettify = { };

  users.users.nettify = {
    isNormalUser = true;
    description = "Nettify work tree (isolated)";
    group = "nettify";
    home = "/home/nettify";
    homeMode = "700";
    shell = pkgs.zsh;

    # No groups: not wheel (no sudo), not podman, not uinput.
    extraGroups = [ ];

    # Its services (Multica daemon, Remote Control, auto-approver) must run
    # with nobody logged in as it.
    linger = true;

    # No password and no SSH key on purpose. With users.mutableUsers = false
    # the account is password-locked, and AllowUsers in modules/nixos/core.nix
    # admits only the personal account over SSH. Reach it with
    # `sudo -iu nettify` or `machinectl shell nettify@`.
  };

  # homeMode is applied only when a home is CREATED. Re-assert both on every
  # boot and activation, so a stray chmod cannot open the personal home to
  # this account, or the reverse.
  systemd.tmpfiles.rules = [
    "z /home/sebastianstupak 0700 sebastianstupak users -"
    "z /home/nettify 0700 nettify nettify -"
  ];

  home-manager.users.nettify = import ../../home/nettify;
}
