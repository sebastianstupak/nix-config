# Agent sandboxes

Multica agent runs on zagreus and hestia run as their own OS user, not as
`sebastianstupak`. Every such user is a **sandbox** declared from one template:
[`modules/nixos/sandbox-users.nix`](../modules/nixos/sandbox-users.nix)
(the user, its group, the assertions, `agent-isolation-check`) and
[`home/sandbox/default.nix`](../home/sandbox/default.nix) (its home-manager
profile). Two sandboxes on zagreus: `agent` for datadir's agents and
`agent-nettify` for Nettify's (see "Nettify" below); hestia has only `agent`.

## Adding a sandbox

One attribute, in `hosts/common/default.nix` (both machines) or a host file:

```nix
my.sandboxes.users.<name> = {
  description = "... agent runs";
  multicaDaemons = [ "main-datadir" ];  # multica-claude-node daemonDefs only
  # homeModules = [ ../home/sandbox/<x>.nix ];  # a daemon multica-claude-node does not run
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

   Leave `multica-daemon-nettify.service` alone here: it moves with "Nettify" below.
4. Check:

   ```bash
   sudo -iu agent agent-isolation-check   # no FAIL, exit 0 (WARN = known gaps)
   ```

## Rollback

`sudo nixos-rebuild switch --rollback`, then
`systemctl --user enable --now multica-daemon.service` as the person.
`agent`'s home stays on disk; delete it by hand if wanted.

## Nettify (`agent-nettify`, zagreus only)

Not a multica-claude-node daemon (that repo never runs Nettify), so
`multicaDaemons = [ "nettify" ]` does not work. The unit
`multica-daemon-nettify.service` comes from
[`home/sandbox/nettify-daemon.nix`](../home/sandbox/nettify-daemon.nix), through
`homeModules` in `hosts/zagreus/default.nix`: profile `nettify`, the old daemon
id, one task, `MemoryHigh=4G`, workspaces
`/home/agent-nettify/dev/nettify/.multica-runs`, the nix `multica` and `claude`.
Home 700, no readers, no keeper.

Logins (decision 2027-01-01): its own Claude login and setup-token, the Multica
profile `nettify`, Linear, and a GitHub fine-grained token for the Nettify
organisation only (code, pull requests, issues). No Teleport, no Azure, no copy
of `~/.config/gh`, `~/.tsh` or `~/.azure`. Tokens are stored with
`nettify-store-credential`, encrypted with `systemd-creds --user` under
`agent-nettify` (a copy from the person's user cannot be decrypted there).
Without them the unit stays stopped, and a switch never restarts it
(`X-SwitchMethod=keep-old`).

### Cutover (the person, on zagreus)

1. Apply (creates `agent-nettify` and writes its unit, stopped):

   ```bash
   sudo nixos-rebuild switch --flake .#zagreus
   ```

2. The nettify-rules checkout, from the person's copy (the repo is private and
   the Nettify token cannot read it). Only committed work comes across:

   ```bash
   git -C ~/dev/nettify bundle create - --all \
     | sudo -iu agent-nettify sh -c 'cat > ~/.cache/tmp/rules.bundle \
         && git clone ~/.cache/tmp/rules.bundle ~/dev/nettify \
         && rm ~/.cache/tmp/rules.bundle'
   # Same remote as the person's checkout (read there, so no URL lives in this file).
   sudo -iu agent-nettify git -C /home/agent-nettify/dev/nettify remote set-url origin \
     "$(git -C ~/dev/nettify remote get-url origin)"
   sudo -iu agent-nettify bash -c 'cd ~/dev/nettify && CLAUDE_CONFIG_DIR=~/.config/claude-code/nettify ./bootstrap.sh'
   ```

3. Logins, each typed in by the person (input hidden, nothing in plain text):

   ```bash
   sudo -iu agent-nettify
   cd ~/dev/nettify && CLAUDE_CONFIG_DIR=~/.config/claude-code/nettify claude
   #   /login as the Nettify agent account, then /mcp -> linear -> authorise, /exit
   CLAUDE_CONFIG_DIR=~/.config/claude-code/nettify claude setup-token   # then:
   nettify-store-credential nettify-claude-oauth # paste the setup-token
   nettify-store-credential nettify-github-token # paste the Nettify-only GitHub token
   multica --profile nettify --server-url https://multica.datadir.dev login --remote
   #   sign in as the Nettify-only Multica user, not ops@
   exit
   ```

4. Check, then swap only while the old daemon is idle:

   ```bash
   sudo -iu agent-nettify nettify-cutover-check     # must end "all checks passed"
   sudo -iu agent-nettify agent-isolation-check     # no FAIL
   # One guarded command: the old daemon is stopped only if it is idle at that
   # moment. Busy or unreadable status = nothing is stopped; run it again later.
   if [ "$(multica --profile nettify daemon status --output json | jq -r .active_task_count)" = 0 ]; then
     systemctl --user disable --now multica-daemon-nettify.service \
       && sudo systemctl --user -M agent-nettify@ enable --now multica-daemon-nettify.service
   else
     echo "old daemon busy or status unknown: nothing stopped, retry later"
   fi
   sudo -iu agent cat /home/agent-nettify/.multica/profiles/nettify/config.json   # must be denied
   ```

   The runtime comes back with the same daemon id (`63ae1e5b-…`); check it is
   online in Multica and let one Nettify test run finish.

### Rollback

```bash
sudo systemctl --user -M agent-nettify@ disable --now multica-daemon-nettify.service
systemctl --user enable --now multica-daemon-nettify.service   # the person's old unit
```

The old unit and its files stay in the person's home until the person deletes
them. To drop the user too: `sudo nixos-rebuild switch --rollback`
(`/home/agent-nettify` stays on disk; delete it by hand if wanted).
