# Moving the nettify tree to its own Linux user (zagreus)

`modules/nixos/nettify-user.nix` creates the `nettify` account and
`home/nettify/default.nix` declares its tools and three user services
(Multica daemon, Claude Remote Control, PR auto-approver). This page covers the
manual, one-off half: moving the data and the logins across. Commands are run
as `sebastianstupak` unless the line says otherwise.

Nothing here deletes the old copy. Delete it only after step 7 passes.

## 0. Quiesce

Let every Claude session running in `~/dev/nettify` finish, or end it. That
includes the Remote Control server's sessions and anything the Multica daemon
is running. Then stop the old units, but keep their files so you can roll back:

```bash
systemctl --user disable --now multica-daemon-nettify claude-rc-nettify nettify-auto-approver
pgrep -a -u "$USER" claude    # nothing should be left running under ~/dev/nettify
```

## 1. Apply

```bash
cd ~/nix-config && git pull
sudo nixos-rebuild switch --flake .#zagreus
```

The new services are skipped, not failed, until their files exist.

## 2. Copy the data (as root: the two homes cannot read each other)

```bash
sudo install -d -o nettify -g nettify -m 700 /home/nettify/dev /home/nettify/.config/claude-code /home/nettify/.multica/profiles /home/nettify/.local/bin
sudo rsync -aHAX ~/dev/nettify/                    /home/nettify/dev/nettify/
sudo rsync -aHAX ~/.config/claude-code/nettify/    /home/nettify/.config/claude-code/nettify/
sudo rsync -aHAX ~/.multica/profiles/nettify/      /home/nettify/.multica/profiles/nettify/
sudo cp ~/.local/bin/multica ~/.local/bin/claude   /home/nettify/.local/bin/
sudo chown -R nettify:nettify /home/nettify
```

The tree is about 18 GB and the Claude store about 2.4 GB.

## 3. Repoint absolute paths

The Claude store's settings (hook paths) and project history name the old home:

```bash
sudo -iu nettify sh -c 'cd ~/.config/claude-code/nettify && sed -i "s#/home/sebastianstupak#/home/nettify#g" settings.json .claude.json'
```

## 4. Logins (as nettify)

```bash
sudo -iu nettify
cd ~/dev/nettify
claude            # /status must show a nettify account; else `claude auth login`
claude setup-token   # optional: a long-lived token for the unattended services
gh auth login     # the GitHub account that should approve and push
```

The Linear MCP login travels with the Claude store. If `/mcp` shows Linear as
unauthenticated, authorise it again there.

Commits are unsigned in this account. To sign them, run `ssh-keygen -t ed25519`
here, add the public key on GitHub as a signing key, and set
`programs.git.signing` in `home/nettify/default.nix`.

## 5. Start the services (as nettify)

```bash
systemctl --user start multica-daemon-nettify claude-rc-nettify nettify-auto-approver
systemctl --user status multica-daemon-nettify claude-rc-nettify nettify-auto-approver
journalctl --user -u multica-daemon-nettify -n 50
```

The Multica runtime "Claude (zagreus nettify)" keeps its daemon id, so it comes
back as the same runtime and its agents stay attached.

## 6. Check the boundary

```bash
sudo -u nettify ls /home/sebastianstupak                   # Permission denied
sudo -u nettify cat /home/sebastianstupak/.config/sops/age/keys.txt   # Permission denied
```

## 7. Clean up, once it has run fine for a few days

```bash
rm ~/.config/systemd/user/{multica-daemon-nettify,claude-rc-nettify,nettify-auto-approver}.service
systemctl --user daemon-reload
rm -rf ~/dev/nettify ~/.config/claude-code/nettify ~/.multica/profiles/nettify
```

`my.claude.profiles.nettify` and `my.orgs.nettify` in
`home/sebastianstupak/default.nix` can then go in a follow-up change.

## Rollback

As nettify: `systemctl --user disable --now multica-daemon-nettify claude-rc-nettify nettify-auto-approver`.
As sebastianstupak: `systemctl --user enable --now` the same three units. The
old copy is untouched until step 7.
