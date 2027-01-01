# Dry run of the zagreus switch, minus the desktop and the secrets: the same
# sandbox template, home-manager template, multica-claude-node activation and
# keeper-local module (from datadir/infrastructure, as zagreus imports it),
# booted in a VM with two sandboxes. It proves what the switch must leave on
# the machine before anyone logs a daemon in:
# - users keeper and keeper-run exist, /var/lib/keeper is 0700 keeper, and
#   keeper runs and refuses politely without its AppRole;
# - only the sandbox with `keeper = true` can reach keeper's socket;
# - home-manager activates each sandbox: mcn-daemon@ units written, the
#   daemon not started (not logged in), TMPDIR private in shells and units;
# - agent-nettify's multica-daemon-nettify unit (home/sandbox/nettify-daemon.nix)
#   is written, and without its logins stays stopped with no restart loop;
#   its nettify-cutover-check fails while the nettify-rules guards are missing.
{ inputs }:
{ ... }:
let
  person = "sebastianstupak";
in
{
  name = "sandbox-switch";

  node.specialArgs = { inherit inputs; };
  # claude-code is unfree; the hosts allow it in modules/nixos/core.nix.
  node.pkgsReadOnly = false;

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        ../modules/nixos/sandbox-users.nix
        inputs.home-manager.nixosModules.home-manager
        ../modules/nixos/keeper-local.nix
      ];

      nixpkgs.config.allowUnfree = true;
      networking.hostName = "zagreus";
      users.mutableUsers = false;
      users.users.${person} = {
        isNormalUser = true;
        uid = 1000;
        extraGroups = [ "wheel" ];
        hashedPassword = "!";
      };

      home-manager = {
        useGlobalPkgs = true;
        useUserPackages = true;
        extraSpecialArgs = { inherit inputs; };
      };

      services.keeper = {
        enable = true;
        machine = "zagreus";
      };

      my.sandboxes = {
        inherit person;
        users.agent = {
          homeMode = "750";
          readers = [ person ];
          multicaDaemons = [ "main-datadir" ];
          keeper = true;
        };
        users.agent-nettify.homeModules = [ ../home/sandbox/nettify-daemon.nix ];
      };

      virtualisation.memorySize = lib.mkDefault 2048;
    };

  testScript = ''
    import shlex

    def login(user, cmd):
        return f"runuser -l {user} -c {shlex.quote(cmd)}"

    machine.wait_for_unit("multi-user.target")

    with subtest("keeper: users, state directory, service up"):
        machine.succeed("id keeper && id keeper-run")
        machine.wait_for_unit("keeper.service")
        out = machine.succeed("stat -c '%U %a' /var/lib/keeper").strip()
        assert out == "keeper 700", out
        try:
            machine.wait_until_succeeds("test -S /run/keeper/agent.sock", timeout=60)
        finally:
            print(machine.execute("journalctl -u keeper.service --no-pager | tail -20")[1])

    with subtest("keeper: only the opted-in sandbox reaches the socket"):
        assert "keeper-clients" in machine.succeed("id -Gn agent").split()
        assert machine.succeed("id -Gn agent-nettify").split() == ["agent-nettify"]
        # agent reaches keeper, which refuses: no AppRole placed yet.
        out = machine.fail(login("agent", "keeper exec KEEPER_CANARY_TEST_TOKEN -- keeper-selftest hash 2>&1"))
        print(out)
        assert "keeper-secret-id" in out, out
        # agent-nettify is not even let through the socket's permissions.
        out = machine.fail(login("agent-nettify", "keeper exec KEEPER_CANARY_TEST_TOKEN -- keeper-selftest hash 2>&1"))
        print(out)
        assert "keeper-secret-id" not in out, out

    with subtest("home-manager activated both sandboxes"):
        for u in ["agent", "agent-nettify"]:
            # home-manager escapes the user name: agent-nettify -> agent\x2dnettify.
            esc = machine.succeed(f"systemd-escape -- {u}").strip()
            machine.wait_for_unit(f"home-manager-{esc}.service")

    with subtest("multica-claude-node: units written, daemon left stopped"):
        machine.succeed("test -f /home/agent/.config/systemd/user/mcn-daemon@.service")
        machine.succeed("test -x /home/agent/.local/bin/mcn-daemon")
        machine.fail("systemctl --user -M agent@ is-active mcn-daemon@main-datadir.service")
        # agent-nettify runs no daemon: nothing from multica-claude-node.
        machine.fail("test -e /home/agent-nettify/.local/bin/mcn-daemon")

    with subtest("nettify daemon: unit written, stopped without its logins"):
        unit = "/home/agent-nettify/.config/systemd/user/multica-daemon-nettify.service"
        machine.succeed(f"test -f {unit}")
        text = machine.succeed(f"cat {unit}")
        assert "X-SwitchMethod=keep-old" in text, text
        assert "--workspaces-root /home/agent-nettify/dev/nettify/.multica-runs" in machine.succeed(
            "cat $(grep -o '/nix/store/[^ ]*-multica-daemon-nettify$' " + unit + ")"
        )
        # No unit of it under any other user.
        machine.fail("test -e /home/agent/.config/systemd/user/multica-daemon-nettify.service")
        # Started by hand, the conditions stop it: not active, not failed, no restarts.
        sysu = "systemctl --user -M agent-nettify@"
        machine.succeed(f"{sysu} start multica-daemon-nettify.service")
        machine.sleep(12)
        show = machine.succeed(f"{sysu} show multica-daemon-nettify.service -p ActiveState -p ConditionResult -p NRestarts")
        print(show)
        assert "ActiveState=inactive" in show and "ConditionResult=no" in show and "NRestarts=0" in show, show

    with subtest("nettify-cutover-check fails closed without the nettify-rules guards"):
        code, out = machine.execute(login("agent-nettify", "nettify-cutover-check"))
        print(out)
        assert code == 1, (code, out)
        assert "FAIL  SessionStart account lock missing" in out, out
        assert "FAIL  credential nettify-claude-oauth missing" in out, out
        # Only agent-nettify may run it.
        code, out = machine.execute(login("agent", "nettify-cutover-check"))
        assert code != 0, (code, out)

    with subtest("tools on the sandbox PATH come from the store"):
        out = machine.succeed(login("agent", "bash -lc 'readlink -f $(command -v multica); multica version'"))
        print(out)
        assert out.startswith("/nix/store/") and "0.19.1" in out, out
        out = machine.succeed(login("agent", "bash -lc 'readlink -f $(command -v claude)'"))
        assert out.startswith("/nix/store/"), out

    with subtest("TMPDIR is private in login shells and in user units"):
        for u in ["agent", "agent-nettify"]:
            want = f"/home/{u}/.cache/tmp"
            assert machine.succeed(login(u, "bash -lc 'echo $TMPDIR'")).strip() == want
            assert machine.succeed(login(u, "zsh -lc 'echo $TMPDIR'")).strip() == want
            env = machine.succeed(f"systemctl --user -M {u}@ show-environment")
            assert f"TMPDIR={want}" in env, env

    with subtest("git identity per sandbox"):
        for u in ["agent", "agent-nettify"]:
            out = machine.succeed(login(u, "git config user.email")).strip()
            assert out == f"{u}-zagreus@noreply.datadir.dev", out

    with subtest("agent-isolation-check passes in the real stack"):
        for u in ["agent", "agent-nettify"]:
            print(machine.succeed(login(u, "agent-isolation-check")))
  '';
}
