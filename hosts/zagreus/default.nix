# zagreus — the AMD HP laptop, daily driver.
#
# Everything shared with the other machine is in ../common. What is here is
# only what distinguishes this one: its name, its password, and the fact that
# it is the machine that prunes the backup repository.
{ ... }:
{
  imports = [
    ../common
    # keeper-local (datadir/infrastructure): the module is reviewed in
    # that repo; this host only switches it on. docs/keeper.md there. The
    # wrapper carries one fix upstream still lacks.
    ../../modules/nixos/keeper-local.nix
  ];

  # Bringing this machine online end to end — the parts that are NOT
  # declarative (its two SSH keys, the gateway NAT rule, Sunshine pairing) plus
  # what to verify afterwards: ../../docs/ZAGREUS.md.
  networking.hostName = "zagreus";

  # ITS OWN WIREGUARD PORT, one above hestia's. Allocation and the reason:
  # ../../modules/nixos/netbird.nix.
  services.netbird.clients.default.port = 51821;

  # THE ONE MACHINE THAT CAN BE WOKEN OVER THE WIRE, which is why this is here
  # and not in ../common. zagreus has onboard Realtek Gigabit (`enp1s0`,
  # `r8169`) and `/proc/acpi/wakeup` already lists it as `NIC` armed for S5;
  # hestia has no built-in Ethernet at all, so there is nothing to arm there.
  #
  # This is what makes my.power.remoteAccessRequiresAC safe to have on: the
  # machine is allowed to sleep on battery precisely because there is a way to
  # get it back. Plugging the charger in wakes it too (the AC adapter is an
  # armed wake source), but that needs somebody in the room.
  #
  # Needs a cable in the socket to do anything — see the option's description
  # for what it has to fight (TLP disables WoL by default) and how to verify.
  my.power.wakeOnLan = [ "enp1s0" ];

  # THE ONE MACHINE THAT PRUNES.
  #
  # Pruning takes an exclusive lock on the shared restic repository, so it has
  # to be exactly one of them — every other machine backs up and expires
  # nothing. While both machines shared a single host entry they both had this
  # set, which is the collision the comment in ../common warns about.
  my.backup.prune = true;

  # THE ONE MACHINE WHOSE MULTICA CLI NIX OWNS. Both agent daemons here run
  # ~/.local/bin/multica, which was a hand install with no pin. hestia's copy
  # comes from chezmoi (multica-claude-node), so it must not set this — two
  # owners of one file. See modules/home/multica-cli.nix.
  my.multica.cli.enable = true;

  # This host's login password.
  #
  # STILL THE SHARED FILE, and deliberately so. The per-host layout and the
  # .sops.yaml rules for secrets/zagreus/ are in place, but splitting the
  # hash means creating a new encrypted file, and a file this option points at
  # that cannot be decrypted locks root and this user out on the next
  # activation — see "The lockout" in secrets/README.md. So the split is a
  # deliberate two-step on each machine, documented there, not something to
  # inherit half-finished.
  #
  # Root-owned 0400 is correct: the reader is update-users-groups.pl running as
  # root, not a user unit. `neededForUsers` makes it available before users are
  # set up rather than only after activation.
  sops.secrets.sebastianstupak-hash = {
    sopsFile = ../../secrets/common/passwords.yaml;
    key = "sebastianstupak-hash";
    neededForUsers = true;
  };

  # Multica daemons of the `agent` sandbox on this machine, as mcn-daemon@<name>
  # user units (../../modules/nixos/sandbox-users.nix). Names are
  # multica-claude-node's node.yaml `daemonDefs`. Each needs a one-time
  # `sudo -iu agent mcn-daemon login <name> < token` before it starts.
  my.sandboxes.users.agent.multicaDaemons = [ "main-datadir" ];

  # keeper-local: `agent` may call `keeper exec` through
  # /run/keeper/agent.sock. `keeper = true` lists it in services.keeper.agentUsers
  # and puts it into group keeper-clients, the one extra group
  # ../../modules/nixos/sandbox-users.nix allows, and only while keeper is on.
  # The AppRole secret_id is placed afterwards by the person:
  # `task bao:keeper-secret-id MACHINE=zagreus` in datadir/infrastructure.
  services.keeper = {
    enable = true;
    machine = "zagreus";
    # Git of the agent goes through keeper on 127.0.0.1: it adds the bot token
    # (git never sees it) and refuses pushes to main. docs/keeper.md "Git".
    gitProxy = {
      enable = true;
      users = [ "agent" ];
    };
  };
  my.sandboxes.users.agent.keeper = true;

  # Nettify's agents, as their own sandbox (DATA-900). Not via multicaDaemons:
  # multica-claude-node has no Nettify daemon and never will, so the unit
  # comes from ../../home/sandbox/nettify-daemon.nix. Home 700, no readers,
  # no keeper: nobody but root and agent-nettify reads its logins. Commits
  # keep the author the person uses under ~/dev/nettify today (decision
  # 2027-01-01); they are unsigned, the sandbox has no signing key.
  # Cutover and rollback: ../../docs/AGENT-USER.md "Nettify".
  my.sandboxes.users.agent-nettify = {
    description = "Nettify agent runs";
    homeModules = [ ../../home/sandbox/nettify-daemon.nix ];
    git = {
      name = "sebastianstupak";
      email = "sebastian.stupak@pm.me";
    };
  };
}
