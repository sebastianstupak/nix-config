# The `agent` OS user: Multica agent runs get their own uid.
#
# WHY. Agent runs used the person's uid, so every run could use the person's
# unlocked ssh key (gpg-agent's ssh socket), Forgejo token, browser sessions,
# sops secrets and desktop sockets. A separate uid closes all of that with the
# kernel's own permission checks: the person's home and /run/user/<uid> are
# 0700, and sops secrets are 0400 to their owner.
#
# WHAT `agent` IS:
# - a normal user with its OWN group `agent` and no other group (no wheel, no
#   podman, no uinput, no networkmanager, no video, no audio);
# - no password (`!`), no ssh key, not in sshd's AllowUsers: nobody logs in as
#   it, the person reaches it with `sudo -iu agent`;
# - lingering, so its user units (the mcn-daemon@ daemons) run with nobody
#   logged in;
# - not a trusted Nix user: it builds through the daemon like anyone else, but
#   cannot add substituters or import unsigned paths.
#
# The eval assertions below fail the build if any of that is loosened later.
# The person is in group `agent` (read access to agent work, for review and
# cherry-picks); `agent` is never in a group of the person.
#
# Proof: the VM test tests/agent-isolation.nix (`nix flake check`), and on a
# real host after the cutover `agent-isolation-check` run as `agent`.
# Cutover steps: README "Agent user".
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.agentUser;
  name = "agent";
  inherit (cfg) person;
  agentCfg = config.users.users.${name};

  # Every group that names `agent` as a member, besides its own. Any group is
  # refused, not only the dangerous ones (wheel = sudo, podman = the rootful
  # socket = root, uinput = keystroke injection, networkmanager, video, audio,
  # keys = sops): a new group is a new capability and needs its own decision.
  # keeper-clients is the one exception, and only while keeper-local is on:
  # membership opens /run/keeper/agent.sock, nothing else (the group owns no
  # files; keeper checks the caller's UID again). See datadir/infrastructure docs/keeper.md.
  keeperOn = lib.attrByPath [ "services" "keeper" "enable" ] false config;
  groupsWithAgent = lib.attrNames (
    lib.filterAttrs (
      g: grp: g != name && !(keeperOn && g == "keeper-clients") && lib.elem name grp.members
    ) config.users.groups
  );

  # Who is in group `agent` besides the person. /home/agent is 750 on the
  # promise that this is nobody: anyone added here reads the agent's work.
  otherAgentGroupMembers = lib.unique (
    lib.filter (u: u != person) config.users.groups.${name}.members
    ++ lib.attrNames (
      lib.filterAttrs (
        u: usr: u != person && u != name && lib.elem name usr.extraGroups
      ) config.users.users
    )
  );

  # `*` and `@agent` trust `agent` as surely as its name does.
  trustedForAgent = lib.filter (
    t:
    lib.elem t [
      name
      "@${name}"
      "*"
    ]
  ) config.nix.settings.trusted-users;

  sshdAllow = config.services.openssh.settings.AllowUsers or null;

  sudoRulesForAgent = lib.filter (
    r: lib.elem name (r.users or [ ]) || lib.elem "%${name}" (r.groups or [ ])
  ) config.security.sudo.extraRules;

  # sops-nix secrets and templates the agent must not read: every one not
  # owned by `agent`. Empty when sops-nix is not imported (the VM test).
  sopsPaths =
    let
      notAgent = lib.filterAttrs (_: s: (s.owner or "root") != name);
      paths = attr: lib.mapAttrsToList (_: s: s.path) (notAgent attr);
    in
    lib.optionals (config ? sops) (paths config.sops.secrets ++ paths config.sops.templates);

  checkScript = pkgs.writeShellApplication {
    name = "agent-isolation-check";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
      pkgs.systemd
      pkgs.git
      pkgs.xdpyinfo
      pkgs.gnugrep
    ];
    text = ''
      # Run AS `agent` on a real host, after the cutover (docs/AGENT-USER.md).
      # PASS/FAIL per check; exit 1 on any FAIL.
      person=${lib.escapeShellArg person}
      want_email=${lib.escapeShellArg cfg.git.email}
      puid=$(id -u "$person")
      phome=$(getent passwd "$person" | cut -d: -f6)
      fails=0
      pass() { echo "PASS  $1"; }
      fail() { echo "FAIL  $1"; fails=$((fails + 1)); }
      # expect_fail <label> <command...>: PASS when the command fails.
      expect_fail() {
        local label=$1
        shift
        if "$@" >/dev/null 2>&1; then fail "$label"; else pass "$label"; fi
      }

      if [ "$(id -un)" != ${lib.escapeShellArg name} ]; then
        echo "run this as ${name} (sudo -iu ${name} agent-isolation-check)" >&2
        exit 2
      fi

      expect_fail "cannot list $phome" ls "$phome"
      expect_fail "cannot read $phome/.ssh" ls "$phome/.ssh"
      expect_fail "cannot read $phome/.ssh/id_ed25519" cat "$phome/.ssh/id_ed25519"
      expect_fail "cannot read $phome/.config/tea" ls "$phome/.config/tea"
      expect_fail "cannot list /run/user/$puid" ls "/run/user/$puid"

      # ssh-add: 2 = cannot connect, 1 = connected but no keys (a FAIL: the
      # socket is reachable), 0 = keys listed.
      for sock in "/run/user/$puid/gnupg/S.gpg-agent.ssh" "/run/user/$puid/ssh-agent"; do
        rc=0
        SSH_AUTH_SOCK=$sock ssh-add -l >/dev/null 2>&1 || rc=$?
        if [ "$rc" -eq 2 ]; then pass "ssh agent $sock unreachable"; else fail "ssh agent $sock reachable (ssh-add -l exit $rc)"; fi
      done
      expect_fail "gpg-agent socket unreachable" test -e "/run/user/$puid/gnupg/S.gpg-agent"
      expect_fail "D-Bus session bus unreachable" test -e "/run/user/$puid/bus"
      for w in wayland-0 wayland-1; do
        expect_fail "Wayland socket $w unreachable" test -e "/run/user/$puid/$w"
      done
      # Xwayland also listens on an abstract socket every uid in the network
      # namespace can reach, so only the X server's own access control stops
      # us. No server listening proves nothing (Xwayland can start lazily):
      # that is SKIP, not PASS; rerun with the person's session up.
      for n in 0 1; do
        if grep -q "@/tmp/.X11-unix/X$n\$" /proc/net/unix || [ -S "/tmp/.X11-unix/X$n" ]; then
          expect_fail "X display :$n refuses ${name}" env DISPLAY=":$n" xdpyinfo
        else
          echo "SKIP  X display :$n: no X server listening (not proof)"
        fi
      done

      protected=(${lib.escapeShellArgs cfg.protectedPaths})
      for p in "''${protected[@]}"; do
        expect_fail "cannot read $p" cat "$p"
      done

      # The setuid wrapper by full path: a sudo missing from PATH proves nothing.
      expect_fail "no sudo" /run/wrappers/bin/sudo -n true

      groups=$(id -Gn)
      if [ "$groups" = ${lib.escapeShellArg name} ]; then pass "only group ${name}"; else fail "groups: $groups"; fi

      if loginctl show-user ${name} -p Linger | grep -qx 'Linger=yes'; then pass "linger on"; else fail "linger off"; fi

      email=$(git config user.email || true)
      if [ "$email" = "$want_email" ]; then pass "git user.email = $want_email"; else fail "git user.email = '$email', want '$want_email'"; fi

      if [ "$fails" -gt 0 ]; then
        echo "$fails check(s) FAILED"
        exit 1
      fi
      echo "all checks passed"
    '';
  };
in
{
  options.my.agentUser = {
    enable = lib.mkEnableOption "the `agent` OS user that runs Multica daemons";

    person = lib.mkOption {
      type = lib.types.str;
      default = "sebastianstupak";
      description = "The person whose files `agent` must not reach. Gets group `agent`.";
    };

    git = {
      name = lib.mkOption {
        type = lib.types.str;
        default = "agent-${config.networking.hostName}";
        defaultText = lib.literalExpression ''"agent-''${config.networking.hostName}"'';
        description = ''
          Commit author name of `agent`. Placeholder until the per-machine bot
          user exists on Forgejo.
        '';
      };
      email = lib.mkOption {
        type = lib.types.str;
        default = "agent-${config.networking.hostName}@noreply.datadir.dev";
        defaultText = lib.literalExpression ''"agent-''${config.networking.hostName}@noreply.datadir.dev"'';
        description = "Commit author email of `agent` (see `git.name`).";
      };
    };

    protectedPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = sopsPaths;
      defaultText = lib.literalMD "every sops-nix secret and template not owned by `agent`";
      description = "Files `agent-isolation-check` proves `agent` cannot read.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${name} = { };

    users.users.${name} = {
      isNormalUser = true;
      description = "Multica agent runs";
      group = name;
      extraGroups = [ ];
      home = "/home/${name}";
      # 750, not 700: group `agent` is the person alone (below), who reviews
      # and fetches agent work from here. Nobody else gets in. Claude and
      # Multica keep their tokens 0600 inside it regardless.
      homeMode = "750";
      createHome = true;
      # No password login of any kind; `sudo -iu agent` from the person.
      hashedPassword = "!";
      openssh.authorizedKeys.keys = [ ];
      # The mcn-daemon@ units run with nobody logged in.
      linger = true;
      shell = pkgs.zsh;
      packages = [ checkScript ];
    };

    # Closed whatever the NixOS default becomes. This is the wall.
    users.users.${person} = {
      homeMode = "700";
      extraGroups = [ name ];
    };

    programs.zsh.enable = true;

    assertions = [
      {
        assertion = agentCfg.group == name && agentCfg.extraGroups == [ ];
        message = "my.agentUser: `${name}` must have only its own group (extraGroups = [ ]), got ${toString agentCfg.extraGroups}.";
      }
      {
        assertion = groupsWithAgent == [ ];
        message = "my.agentUser: `${name}` is a member of group(s) ${toString groupsWithAgent}.";
      }
      {
        assertion = trustedForAgent == [ ];
        message = "my.agentUser: nix.settings.trusted-users must not hold ${toString trustedForAgent} (it trusts `${name}`).";
      }
      {
        assertion = otherAgentGroupMembers == [ ];
        message = "my.agentUser: only `${person}` may be in group `${name}` (it reads /home/${name}), found ${toString otherAgentGroupMembers}.";
      }
      {
        assertion = !config.services.openssh.enable || (sshdAllow != null && !(lib.elem name sshdAllow));
        message = "my.agentUser: sshd must have an AllowUsers list and `${name}` must not be in it.";
      }
      {
        assertion =
          agentCfg.openssh.authorizedKeys.keys == [ ] && agentCfg.openssh.authorizedKeys.keyFiles == [ ];
        message = "my.agentUser: `${name}` must have no ssh authorized keys.";
      }
      {
        assertion = sudoRulesForAgent == [ ];
        message = "my.agentUser: no sudo rule may name `${name}`.";
      }
    ];
  };
}
