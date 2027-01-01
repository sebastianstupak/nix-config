# Agent user

Multica agent runs on zagreus and hestia run as their own OS user, `agent`,
not as `sebastianstupak`. The module is
[`modules/nixos/agent-user.nix`](../modules/nixos/agent-user.nix), its home is
[`home/agent/default.nix`](../home/agent/default.nix).

## What `agent` can do

1. Run the `mcn-daemon@<name>` user units from multica-claude-node. It lingers,
   so they run with nobody logged in. Which daemons: `hosts/<host>/default.nix`.
2. Use `claude` (the same nix package as the person), the pinned `multica` CLI
   (`pkgs/multica-cli.nix`, same release as multica-claude-node's node.yaml),
   `git`, and the Nix daemon as an ordinary (not trusted) user.
3. Commit as `my.agentUser.git.{name,email}`: `agent-<host>` /
   `agent-<host>@noreply.datadir.dev` until the per-machine bot account exists. No signing key.
4. Keep its work in `/home/agent` (mode 750). The workspaces are
   `/home/agent/multica_workspaces_<daemon>`. The person is in group `agent` and
   can read and `git fetch` from there; nobody else can.

## What `agent` cannot do

1. Read the person's home (`~/.ssh`, `~/.config/tea`, browser profiles): it is 700.
2. Reach the person's gpg/ssh agent, D-Bus, Wayland or X sockets:
   `/run/user/<person uid>` is 700.
3. Read sops secrets or rendered templates: each is 0400 to its owner.
4. sudo, log in over ssh (not in `AllowUsers`, no key), log in with a password
   (`!`), or add Nix substituters (not in `trusted-users`).
5. Join any group. Eval assertions fail the build if `agent` gets a group, a
   sudo rule, an ssh key, `trusted-users`, or a place in `AllowUsers`. The one
   exception is `keeper-clients`, and only while `services.keeper` is on
   (zagreus): it opens keeper-local's socket and nothing else
   (datadir/infrastructure, docs/keeper.md there).

Proof: the `agent-isolation` VM test in `nix flake check`, and
`agent-isolation-check` on the real host (below).

## Known gaps

1. Other users can read `/proc/<pid>/cmdline` of the person's processes. A
   secret on a command line is visible to `agent`. Follow-up: `hidepid`.
2. Xwayland's abstract X11 socket is reachable from any uid in the same network
   namespace. `agent-isolation-check` tests that the X server refuses `agent`;
   a FAIL there blocks the cutover.

## Cutover (per host, done by the person)

Nothing changes on a machine until this is done. Agents lose push access until
the per-machine bot login exists, so do it after that.

1. Apply. On `main`, cherry-pick the `multica-claude-node` adoption first, then this branch (signed), then:

   ```bash
   sudo nixos-rebuild switch --flake .#zagreus   # or .#hestia
   ```

   This creates `agent` and writes its units. Its daemons stay stopped: they are
   not logged in yet. The person's old `multica-daemon*.service` keep running.
2. Log `agent` in (the same tokens, moved, never pasted into an issue):

   ```bash
   sudo -iu agent mcn-daemon login main-datadir < <token file>   # zagreus
   sudo -iu agent claude                                         # then /login
   ```

   Reuse the old daemon's id (from the person's `~/.multica/config.json`) so
   agents stay bound to the same runtime.
3. Wait until the old daemon is idle, then swap:

   ```bash
   multica daemon status --output json    # active_task_count must be 0
   systemctl --user disable --now multica-daemon.service
   sudo systemctl --user -M agent@ start mcn-daemon@main-datadir
   ```

   Leave `multica-daemon-nettify.service` alone: it moves to a user of its own later.
4. Check:

   ```bash
   sudo -iu agent agent-isolation-check   # every line PASS, exit 0
   ```

## Rollback

`sudo nixos-rebuild switch --rollback`, then
`systemctl --user enable --now multica-daemon.service` as the person.
`agent`'s home stays on disk; delete it by hand if wanted.
