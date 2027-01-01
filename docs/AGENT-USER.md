# Agent sandboxes

Multica agent runs on zagreus and hestia run as their own OS user, not as
`sebastianstupak`. Every such user is a **sandbox** declared from one template:
[`modules/nixos/sandbox-users.nix`](../modules/nixos/sandbox-users.nix)
(the user, its group, the assertions, `agent-isolation-check`) and
[`home/sandbox/default.nix`](../home/sandbox/default.nix) (its home-manager
profile). Today there is one sandbox, `agent`, for datadir's agents.

## Adding a sandbox

One attribute, in `hosts/common/default.nix` (both machines) or a host file:

```nix
my.sandboxes.users.agent-nettify = {
  description = "Nettify agent runs";
  multicaDaemons = [ "nettify" ];   # multica-claude-node daemonDefs
  # homeMode = "700";               # default; "750" + readers to let someone read it
  # readers = [ ];                  # never another sandbox (refused)
  # keeper = false;                 # true: may call `keeper exec` (keeper-local on)
  # git.email = "...";              # default <name>-<host>@noreply.datadir.dev
};
```

The build refuses a sandbox that gets any extra group, a sudo rule, an ssh key,
a place in sshd `AllowUsers` or Nix `trusted-users` (by name, `@group` or `*`),
a reader that is another sandbox, or `keeper = true` without keeper running.

## What a sandbox can do

1. Run its `mcn-daemon@<name>` user units from multica-claude-node
   (`multicaDaemons`). It lingers, so they run with nobody logged in.
2. Use `claude` (the same nix package as the person), the pinned `multica` CLI
   (`pkgs/multica-cli.nix`, same release as multica-claude-node's node.yaml),
   `git`, and the Nix daemon as an ordinary (not trusted) user.
3. Commit as `git.{name,email}`: `<name>-<host>` /
   `<name>-<host>@noreply.datadir.dev` until it has a bot account. No signing key.
4. Keep its work in `/home/<name>`. The workspaces are
   `/home/<name>/multica_workspaces_<daemon>`. Scratch files go to its own
   `TMPDIR`, `~/.cache/tmp` (700, aged after 10 days), not the shared `/tmp`.
5. `agent` only: its home is 750 and the person is its one reader, so agent work
   can be read and `git fetch`ed without sudo. It may call `keeper exec` on
   zagreus (`keeper = true`).

## What a sandbox cannot do

1. Read the person's home (`~/.ssh`, `~/.config/tea`, browser profiles): it is 700.
2. Reach the person's gpg/ssh agent, D-Bus, Wayland or X sockets:
   `/run/user/<person uid>` is 700.
3. Read sops secrets or rendered templates: each is 0400 to its owner.
4. Read another sandbox's home or `/run/user/<uid>`.
5. sudo, log in over ssh (not in `AllowUsers`, no key), log in with a password
   (`!`), or add Nix substituters (not in `trusted-users`).
6. Join any group but its own. The one exception is `keeper-clients`, only with
   `keeper = true` and only while `services.keeper` is on: it opens keeper-local's
   socket and nothing else (datadir/infrastructure, docs/keeper.md there).

Proof, in `nix flake check`:
- `agent-isolation`: two sandboxes and a stand-in person; every denial above,
  each with a control that the target exists.
- `sandbox-switch`: the zagreus stack without desktop or secrets (the sandbox
  and home templates, multica-claude-node activation, keeper-local): users
  `keeper`/`keeper-run`, `/var/lib/keeper` 0700, keeper up and refusing until its
  AppRole exists, only `agent` reaches its socket, daemon units written but not
  started, `TMPDIR` private in shells and user units.

On a real host: `sudo -iu <name> agent-isolation-check` (PASS/FAIL per line,
WARN for the known gaps below).

## Known gaps

1. Loopback TCP is shared by every uid. Local services of the person (adb on
   5037, radicale, dev servers, local MCP bridges) answer a sandbox too.
   `agent-isolation-check` lists them as WARN. Closing it needs a per-uid
   firewall or a network namespace per sandbox (own follow-up).
2. Other users can read `/proc/<pid>/cmdline` of the person's processes. A
   secret on a command line is visible to a sandbox. Follow-up: `hidepid`.
3. Xwayland's abstract X11 socket is reachable from any uid in the same network
   namespace. `agent-isolation-check` tests that the X server refuses the
   sandbox; a FAIL there blocks the cutover.
4. The person's own files in `/tmp` stay world-readable (umask 022): sandboxes
   no longer write there, but can still read what the person leaves there.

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
   sudo -iu agent agent-isolation-check   # no FAIL, exit 0 (WARN = known gaps)
   ```

## Rollback

`sudo nixos-rebuild switch --rollback`, then
`systemctl --user enable --now multica-daemon.service` as the person.
`agent`'s home stays on disk; delete it by hand if wanted.
