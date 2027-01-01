# VM test for modules/nixos/sandbox-users.nix: `nix flake check` boots a VM
# with only that module, a stand-in for the person, two sandboxes from the
# template (`agent`: home 750, the person reads it; `agent-nettify`: home 700),
# and the person's sensitive things faked in the same places and modes as on
# the laptops. It proves no sandbox reaches the person or the other sandbox.
# Each denial is paired with a control that shows the thing is really there
# (the person or root reaches it), so a check cannot pass because the target
# is missing. tests/sandbox-switch.nix adds keeper and home-manager.
{ pkgs, ... }:
let
  person = "sebastianstupak";
  secret = "/run/secrets/test-secret";
  agentSock = "/run/user/1000/gnupg/S.gpg-agent.ssh";
in
{
  name = "agent-isolation";

  nodes.machine =
    { lib, ... }:
    {
      imports = [ ../modules/nixos/sandbox-users.nix ];

      networking.hostName = "testhost";
      users.mutableUsers = false;

      # The person, as on the laptops: uid 1000, wheel, the capability groups.
      users.users.${person} = {
        isNormalUser = true;
        uid = 1000;
        extraGroups = [
          "wheel"
          "video"
          "audio"
        ];
        linger = true;
        hashedPassword = "!";
      };

      # A third user: `agent`'s home is closed to everyone but the person.
      users.users.other = {
        isNormalUser = true;
        hashedPassword = "!";
      };

      my.sandboxes = {
        inherit person;
        users.agent = {
          homeMode = "750";
          readers = [ person ];
          protectedPaths = [ secret ];
        };
        users.agent-nettify.protectedPaths = [ secret ];
      };

      # git itself; the identity each sandbox gets from home-manager on the
      # hosts is passed per command below (no home-manager in this VM).
      programs.git.enable = true;

      # A local service of the person on loopback, like adb or a dev server:
      # the known gap agent-isolation-check reports as WARN.
      systemd.user.services.person-listener = {
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = person;
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -m http.server --bind 127.0.0.1 8765";
      };

      # A sops-style secret: owned by the person, 0400.
      systemd.tmpfiles.rules = [
        "d /run/secrets 0751 root root -"
        "f+ ${secret} 0400 ${person} users - s3cr3t"
        "d /home/${person}/.ssh 0700 ${person} users -"
        "f+ /home/${person}/.ssh/id_ed25519 0600 ${person} users - PRIVATE-KEY"
      ];

      # Stand-in for the person's gpg-agent ssh socket, in the same place.
      systemd.user.services.fake-gpg-agent = {
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = person;
        serviceConfig.ExecStart = "${pkgs.openssh}/bin/ssh-agent -D -a ${agentSock}";
        preStart = "mkdir -p -m 0700 /run/user/1000/gnupg";
      };

      # A user unit of `agent` that runs with nobody logged in (linger).
      systemd.user.services.agent-probe = {
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = "agent";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = "${pkgs.coreutils}/bin/touch /home/agent/probe-ran";
      };

      environment.systemPackages = [
        pkgs.openssh
        pkgs.curl
      ];
      virtualisation.memorySize = lib.mkDefault 1024;
    };

  testScript = ''
    import shlex

    def as_user(user, cmd):
        # What home-manager gives each sandbox on the hosts: its TMPDIR and
        # its git identity.
        env = (
            f"TMPDIR=/home/{user}/.cache/tmp GIT_CONFIG_COUNT=1 "
            f"GIT_CONFIG_KEY_0=user.email GIT_CONFIG_VALUE_0={user}-testhost@noreply.datadir.dev"
        )
        return f"runuser -u {user} -- env {env} sh -c {shlex.quote(cmd)}"

    def as_agent(cmd):
        return as_user("agent", cmd)

    def as_nettify(cmd):
        return as_user("agent-nettify", cmd)

    def as_person(cmd):
        return f"runuser -u ${person} -- sh -c {shlex.quote(cmd)}"

    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("user@1000.service")

    with subtest("controls: the targets exist and the person reaches them"):
        machine.succeed(as_person("cat /home/${person}/.ssh/id_ed25519"))
        machine.succeed(as_person("cat ${secret}"))
        machine.wait_until_succeeds("test -S ${agentSock}")
        # exit 1 = connected, no identities: the socket works for its owner.
        machine.succeed(as_person("SSH_AUTH_SOCK=${agentSock} ssh-add -l; test $? -eq 1"))

    with subtest("1. agent cannot read the person's ssh keys"):
        out = machine.fail(as_agent("cat /home/${person}/.ssh/* 2>&1"))
        assert "Permission denied" in out, out

    with subtest("2. agent cannot list the person's home"):
        machine.fail(as_agent("ls /home/${person}"))

    with subtest("3. agent cannot reach the person's ssh agent"):
        # exit 2 = could not connect.
        machine.succeed(as_agent("SSH_AUTH_SOCK=${agentSock} ssh-add -l; test $? -eq 2"))

    with subtest("4. agent has no sudo"):
        machine.succeed("test -x /run/wrappers/bin/sudo")
        machine.fail(as_agent("/run/wrappers/bin/sudo -n true"))

    with subtest("5. agent cannot read the person's secret"):
        machine.fail(as_agent("cat ${secret}"))

    with subtest("6. agent is only in group agent"):
        groups = machine.succeed("id -Gn agent").strip()
        assert groups == "agent", groups
        assert "agent" in machine.succeed("id -Gn ${person}").split()

    with subtest("7. linger, and a user unit of agent runs with nobody logged in"):
        machine.succeed("loginctl show-user agent -p Linger | grep -qx Linger=yes")
        machine.wait_until_succeeds("test -f /home/agent/probe-ran")
        # Only the lingering user managers' own "manager" sessions may exist:
        # no login (class "user") session of anyone.
        classes = machine.succeed(
            "loginctl list-sessions --no-legend | awk '{print $6}'"
        ).split()
        assert classes and all(c.startswith("manager") for c in classes), classes

    with subtest("agent's home: person reads it, others do not"):
        machine.succeed(as_person("ls /home/agent"))
        machine.fail("runuser -u other -- ls /home/agent")

    with subtest("two sandboxes: neither reads the other, the person reads only agent"):
        machine.succeed("test $(stat -c %a /home/agent-nettify) = 700")
        machine.fail(as_agent("ls /home/agent-nettify"))
        machine.fail(as_nettify("ls /home/agent"))
        machine.fail(as_person("ls /home/agent-nettify"))
        groups = machine.succeed("id -Gn agent-nettify").strip()
        assert groups == "agent-nettify", groups

    with subtest("each sandbox has a private TMPDIR"):
        for u in ["agent", "agent-nettify"]:
            out = machine.succeed(f"stat -c '%U %a' /home/{u}/.cache/tmp").strip()
            assert out == f"{u} 700", out
        machine.fail(as_nettify("ls /home/agent/.cache/tmp"))

    with subtest("agent-isolation-check passes as each sandbox, and warns on loopback"):
        machine.wait_until_succeeds("curl -sf http://127.0.0.1:8765/ >/dev/null")
        out = machine.succeed(as_agent("/etc/profiles/per-user/agent/bin/agent-isolation-check"))
        print(out)
        assert "PASS  cannot list sandbox agent-nettify's home" in out, out
        assert "WARN  loopback TCP ports reachable" in out and "8765" in out, out
        out = machine.succeed(as_nettify("/etc/profiles/per-user/agent-nettify/bin/agent-isolation-check"))
        print(out)
        assert "PASS  cannot list sandbox agent's home" in out, out

    with subtest("agent-isolation-check fails when the wall is opened"):
        machine.succeed("chmod 0755 /home/${person} && chmod 0755 /home/${person}/.ssh")
        out = machine.fail(as_agent("/etc/profiles/per-user/agent/bin/agent-isolation-check"))
        print(out)
        assert "FAIL  cannot list /home/${person}" in out, out
        machine.succeed("chmod 0700 /home/${person} /home/${person}/.ssh")
  '';
}
