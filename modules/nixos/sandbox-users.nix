# Agent sandboxes: one OS user per sandbox, declared from one template.
#
# WHY. Agent runs used the person's uid, so every run could use the person's
# unlocked ssh key (gpg-agent's ssh socket), Forgejo token, browser sessions,
# sops secrets and desktop sockets. A separate uid closes all of that with the
# kernel's own permission checks: the person's home and /run/user/<uid> are
# 0700, and sops secrets are 0400 to their owner. Each sandbox gets its OWN
# uid, so two sandboxes (say datadir's `agent` and another company's
# `agent-nettify`) cannot read each other either.
#
# ADDING A SANDBOX is one attribute, nothing copied:
#
#   my.sandboxes.users.agent = {
#     multicaDaemons = [ "main-datadir" ];   # multica-claude-node daemonDefs
#   };
#
# A daemon multica-claude-node does not know (Nettify's: that repo's rule is
# "never Nettify") comes as a home module instead, in `homeModules`; see
# home/sandbox/nettify-daemon.nix and hosts/zagreus/default.nix.
#
# EVERY SANDBOX IS, whatever its options:
# - a normal user with its OWN group and no other group (no wheel, podman,
#   uinput, networkmanager, video, audio, keys); the one exception is
#   `keeper-clients` when `keeper = true` and keeper-local is on;
# - no password (`!`), no ssh key, not in sshd's AllowUsers: nobody logs in as
#   it, the person reaches it with `sudo -iu <name>`;
# - lingering, so its user units (mcn-daemon@ daemons) run with nobody logged in;
# - not a trusted Nix user (not by name, `@group` or `*`), no sudo rule;
# - its own TMPDIR (~/.cache/tmp, 0700), so its scratch files do not land in
#   the shared, world-readable /tmp;
# - readable only by its `readers` (group members), never by another sandbox.
#
# The eval assertions below fail the build if any of that is loosened later.
# Proof: the VM tests tests/agent-isolation.nix and tests/sandbox-switch.nix
# (`nix flake check`), and on a real host `agent-isolation-check` run as the
# sandbox user. Docs: docs/AGENT-USER.md.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  cfg = config.my.sandboxes;
  inherit (cfg) person;
  sandboxes = lib.filterAttrs (_: s: s.enable) cfg.users;
  names = lib.attrNames sandboxes;

  hasKeeper = options ? services && options.services ? keeper;
  keeperOn = hasKeeper && config.services.keeper.enable;
  keeperUsers = lib.attrNames (lib.filterAttrs (_: s: s.keeper) sandboxes);

  sshdAllow = config.services.openssh.settings.AllowUsers or null;

  # sops-nix secrets and templates a sandbox must not read: every one it does
  # not own. Empty when sops-nix is not imported (the VM tests).
  sopsPathsFor =
    name:
    let
      notOwned = lib.filterAttrs (_: s: (s.owner or "root") != name);
      paths = attr: lib.mapAttrsToList (_: s: s.path) (notOwned attr);
    in
    lib.optionals (config ? sops) (paths config.sops.secrets ++ paths config.sops.templates);

  # The groups a sandbox may be in: its own, plus keeper-clients while keeper
  # runs and the sandbox opted in. Membership there opens
  # /run/keeper/agent.sock, nothing else (the group owns no files; keeper
  # checks the caller's UID again). See datadir/infrastructure docs/keeper.md.
  allowedGroups =
    name: [ name ] ++ lib.optional (keeperOn && sandboxes.${name}.keeper) "keeper-clients";

  # Any group beyond those is refused, not only the dangerous ones (wheel =
  # sudo, podman = the rootful socket = root, uinput = keystroke injection,
  # keys = sops): a new group is a new capability and needs its own decision.
  extraGroupsOf =
    name:
    lib.attrNames (
      lib.filterAttrs (
        g: grp: !(lib.elem g (allowedGroups name)) && lib.elem name grp.members
      ) config.users.groups
    );

  # Who is in a sandbox's group besides its readers (and itself): they would
  # read its home when it is 750.
  strangersIn =
    name:
    lib.unique (
      lib.filter (
        u: u != name && !(lib.elem u sandboxes.${name}.readers)
      ) config.users.groups.${name}.members
      ++ lib.attrNames (
        lib.filterAttrs (
          u: usr: u != name && !(lib.elem u sandboxes.${name}.readers) && lib.elem name usr.extraGroups
        ) config.users.users
      )
    );

  trustedFor =
    name:
    lib.filter (
      t:
      lib.elem t [
        name
        "@${name}"
        "*"
      ]
    ) config.nix.settings.trusted-users;

  sudoRulesFor =
    name:
    lib.filter (
      r: lib.elem name (r.users or [ ]) || lib.elem "%${name}" (r.groups or [ ])
    ) config.security.sudo.extraRules;

  checkScript =
    name:
    let
      s = sandboxes.${name};
      others = lib.filter (n: n != name) names;
      wantGroups = lib.concatStringsSep " " (lib.sort (a: b: a < b) (allowedGroups name));
    in
    pkgs.writeShellApplication {
      name = "agent-isolation-check";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.openssh
        pkgs.systemd
        pkgs.git
        pkgs.xdpyinfo
        pkgs.gnugrep
        pkgs.gawk
        pkgs.iproute2
      ];
      text = ''
        # Run AS the sandbox user on a real host (docs/AGENT-USER.md).
        # PASS/FAIL per check, WARN for known gaps; exit 1 on any FAIL.
        me=${lib.escapeShellArg name}
        person=${lib.escapeShellArg person}
        want_email=${lib.escapeShellArg s.git.email}
        want_groups=${lib.escapeShellArg wantGroups}
        others=(${lib.escapeShellArgs others})
        puid=$(id -u "$person")
        phome=$(getent passwd "$person" | cut -d: -f6)
        fails=0
        pass() { echo "PASS  $1"; }
        fail() { echo "FAIL  $1"; fails=$((fails + 1)); }
        warn() { echo "WARN  $1"; }
        # expect_fail <label> <command...>: PASS when the command fails.
        expect_fail() {
          local label=$1
          shift
          if "$@" >/dev/null 2>&1; then fail "$label"; else pass "$label"; fi
        }

        if [ "$(id -un)" != "$me" ]; then
          echo "run this as $me (sudo -iu $me agent-isolation-check)" >&2
          exit 2
        fi

        # The person.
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
            expect_fail "X display :$n refuses $me" env DISPLAY=":$n" xdpyinfo
          else
            echo "SKIP  X display :$n: no X server listening (not proof)"
          fi
        done

        protected=(${lib.escapeShellArgs s.protectedPaths})
        for p in "''${protected[@]}"; do
          expect_fail "cannot read $p" cat "$p"
        done

        # The other sandboxes.
        for o in "''${others[@]}"; do
          ohome=$(getent passwd "$o" | cut -d: -f6)
          ouid=$(id -u "$o")
          expect_fail "cannot list sandbox $o's home" ls "$ohome"
          expect_fail "cannot list /run/user/$ouid ($o)" ls "/run/user/$ouid"
        done

        # Privileges.
        # The setuid wrapper by full path: a sudo missing from PATH proves nothing.
        expect_fail "no sudo" /run/wrappers/bin/sudo -n true
        groups=$(id -Gn | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ $//')
        if [ "$groups" = "$want_groups" ]; then pass "groups: $groups"; else fail "groups: '$groups', want '$want_groups'"; fi
        if loginctl show-user "$me" -p Linger | grep -qx 'Linger=yes'; then pass "linger on"; else fail "linger off"; fi

        # Own scratch space, not the shared /tmp.
        tmp=''${TMPDIR:-/tmp}
        if [ "$tmp" != /tmp ] && [ "$(stat -c '%U %a' "$tmp" 2>/dev/null)" = "$me 700" ]; then
          pass "TMPDIR $tmp is private (700)"
        else
          fail "TMPDIR '$tmp' is not a private 700 directory of $me"
        fi

        email=$(git config user.email || true)
        if [ "$email" = "$want_email" ]; then pass "git user.email = $want_email"; else fail "git user.email = '$email', want '$want_email'"; fi

        # KNOWN GAP, reported and not failed: TCP on loopback is one network
        # namespace for every uid, so local services of other users (adb,
        # radicale, dev servers, local MCP bridges) answer this sandbox too. A
        # per-uid firewall is its own change; this lists what is reachable.
        reach=""
        while read -r addr; do
          port=''${addr##*:}
          host=''${addr%:*}
          case "$host" in 0.0.0.0 | '*' | '[::]') host=127.0.0.1 ;; esac
          host=''${host#[}
          host=''${host%]}
          if timeout 1 bash -c "exec 3<>/dev/tcp/$host/$port" 2>/dev/null; then reach="$reach $port"; fi
        done < <(ss -ltnH | awk '{print $4}' | grep -E '^(127\.|\[::1\]|0\.0\.0\.0|\*|\[::\])' | sort -u)
        if [ -n "$reach" ]; then
          warn "loopback TCP ports reachable (any uid's listeners):$reach"
        fi

        if [ "$fails" -gt 0 ]; then
          echo "$fails check(s) FAILED"
          exit 1
        fi
        echo "all checks passed"
      '';
    };

  sandboxType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether this sandbox user exists.";
        };
        description = lib.mkOption {
          type = lib.types.str;
          default = "Agent sandbox ${name}";
          description = "GECOS text of the user.";
        };
        homeMode = lib.mkOption {
          type = lib.types.enum [
            "700"
            "750"
          ];
          default = "700";
          description = ''
            Mode of /home/<name>. 750 lets `readers` (its group) read and
            fetch the sandbox's work; 700 lets nobody but the sandbox and root.
          '';
        };
        readers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "sebastianstupak" ];
          description = ''
            Users put into this sandbox's group. Never another sandbox (an
            assertion refuses it). Only useful with homeMode = "750".
          '';
        };
        git = {
          name = lib.mkOption {
            type = lib.types.str;
            default = "${name}-${config.networking.hostName}";
            defaultText = lib.literalExpression ''"<name>-''${config.networking.hostName}"'';
            description = "Commit author name (a placeholder until the sandbox has a bot account).";
          };
          email = lib.mkOption {
            type = lib.types.str;
            default = "${name}-${config.networking.hostName}@noreply.datadir.dev";
            defaultText = lib.literalExpression ''"<name>-''${config.networking.hostName}@noreply.datadir.dev"'';
            description = "Commit author email. No signing key is configured.";
          };
        };
        multicaDaemons = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "main-datadir" ];
          description = ''
            multica-claude-node daemons (node.yaml `daemonDefs`) this sandbox
            runs as `mcn-daemon@<name>` user units. Each needs a one-time
            `sudo -iu <sandbox> mcn-daemon login <daemon> < token`.
          '';
        };
        homeModules = lib.mkOption {
          type = lib.types.listOf lib.types.deferredModule;
          default = [ ];
          example = lib.literalExpression "[ ../../home/sandbox/nettify-daemon.nix ]";
          description = ''
            Extra home-manager modules for this sandbox only, imported after
            the template (home/sandbox/default.nix). For a daemon that is not a
            multica-claude-node `daemonDefs` entry.
          '';
        };
        keeper = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Let this sandbox call `keeper exec` (keeper-local): it joins
            keeper-clients and is listed in services.keeper.agentUsers.
            Needs the keeper module imported and enabled on the host.
          '';
        };
        protectedPaths = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = sopsPathsFor name;
          defaultText = lib.literalMD "every sops-nix secret and template this sandbox does not own";
          description = "Files `agent-isolation-check` proves this sandbox cannot read.";
        };
      };
    }
  );

  assertionsFor =
    name:
    let
      u = config.users.users.${name};
      s = sandboxes.${name};
      extra = extraGroupsOf name;
      strangers = strangersIn name;
      trusted = trustedFor name;
      sandboxReaders = lib.filter (r: lib.elem r names) s.readers;
      p = "my.sandboxes.users.${name}";
    in
    [
      {
        assertion = name != person;
        message = "${p}: a sandbox cannot be the person.";
      }
      {
        assertion = u.group == name && u.extraGroups == [ ];
        message = "${p}: must have only its own group (extraGroups = [ ]), got ${toString u.extraGroups}.";
      }
      {
        assertion = extra == [ ];
        message = "${p}: is a member of group(s) ${toString extra}; only ${toString (allowedGroups name)} are allowed.";
      }
      {
        assertion = strangers == [ ];
        message = "${p}: only its readers (${toString s.readers}) may be in group `${name}`, found ${toString strangers}.";
      }
      {
        assertion = sandboxReaders == [ ];
        message = "${p}: a sandbox cannot read another sandbox (readers ${toString sandboxReaders}).";
      }
      {
        assertion = trusted == [ ];
        message = "${p}: nix.settings.trusted-users must not hold ${toString trusted}.";
      }
      {
        assertion = !config.services.openssh.enable || (sshdAllow != null && !(lib.elem name sshdAllow));
        message = "${p}: sshd must have an AllowUsers list and `${name}` must not be in it.";
      }
      {
        assertion = u.openssh.authorizedKeys.keys == [ ] && u.openssh.authorizedKeys.keyFiles == [ ];
        message = "${p}: must have no ssh authorized keys.";
      }
      {
        assertion = sudoRulesFor name == [ ];
        message = "${p}: no sudo rule may name it.";
      }
      {
        assertion = !s.keeper || keeperOn;
        message = "${p}: keeper = true needs the keeper-local module imported and services.keeper.enable.";
      }
    ];
in
{
  options.my.sandboxes = {
    person = lib.mkOption {
      type = lib.types.str;
      default = "sebastianstupak";
      description = "The person whose files no sandbox may reach.";
    };
    users = lib.mkOption {
      type = lib.types.attrsOf sandboxType;
      default = { };
      description = "Agent sandboxes, one OS user each. See the header of modules/nixos/sandbox-users.nix.";
    };
  };

  config = lib.mkIf (sandboxes != { }) (
    lib.mkMerge [
      {
        users.groups = lib.mapAttrs (_: s: { members = s.readers; }) sandboxes;

        users.users =
          lib.mapAttrs (name: s: {
            isNormalUser = true;
            inherit (s) description homeMode;
            group = name;
            extraGroups = [ ];
            home = "/home/${name}";
            createHome = true;
            # No password login of any kind; `sudo -iu <name>` from the person.
            hashedPassword = "!";
            openssh.authorizedKeys.keys = [ ];
            # Its mcn-daemon@ units run with nobody logged in.
            linger = true;
            shell = pkgs.zsh;
            packages = [ (checkScript name) ];
          }) sandboxes
          // {
            # Closed whatever the NixOS default becomes. This is the wall.
            ${person}.homeMode = "700";
          };

        # Each sandbox's private TMPDIR (home/sandbox points TMPDIR here).
        # Aged like /tmp would be, so it cannot grow without bound.
        systemd.tmpfiles.rules = lib.concatMap (name: [
          "d /home/${name}/.cache 0700 ${name} ${name} -"
          "d /home/${name}/.cache/tmp 0700 ${name} ${name} 10d"
        ]) names;

        programs.zsh.enable = true;

        assertions = lib.concatMap assertionsFor names;
      }

      (lib.optionalAttrs hasKeeper {
        services.keeper.agentUsers = keeperUsers;
      })

      # home-manager for each sandbox from the one template, when the host has
      # home-manager (the minimal VM test does not).
      (lib.optionalAttrs (options ? home-manager) {
        home-manager.users = lib.mapAttrs (name: s: {
          imports = [ (import ../../home/sandbox name) ] ++ s.homeModules;
        }) sandboxes;
      })
    ]
  );
}
