# AGENTS.md

Guidance for AI agents (and humans) working in this repository. This is a
**flake-based NixOS configuration** for **two physical machines, one host entry
each**, user `sebastianstupak`:

| host | machine | notes |
| --- | --- | --- |
| `zagreus` | AMD HP laptop, daily driver | prunes the restic repository |
| `hestia` | HP ZBook Firefly 14 G10, Intel i7-1355U | backs up, expires nothing |

Both import `hosts/common/`, which holds every module and all shared settings —
so a change there affects both machines. A host entry holds only what
distinguishes it: its hostname, its password secret, and whether it prunes.

They shared ONE entry until the second machine needed its own hostname and
password: a single `nixosConfiguration` can only produce one
`networking.hostName` and one `hashedPasswordFile`, and Nix cannot branch on
which machine is evaluating. See README "Two machines" and rule 7 below. Keep
changes small, formatted, and committed. Follow the rules below exactly.

## Commands

All commands run from the repo root. `<host>` is `zagreus` or `hestia`.

```bash
# Apply config: build + activate + set as boot default (needs root).
# USE THIS MACHINE'S HOST — they are no longer the same entry.
sudo nixos-rebuild switch --flake .#zagreus   # the AMD HP laptop
sudo nixos-rebuild switch --flake .#hestia       # the Intel machine

# Stage for next boot only — safer for risky changes (kernel, bootloader, FS)
sudo nixos-rebuild boot --flake .#zagreus

# Build WITHOUT activating — the dry test to run after editing
nixos-rebuild build --flake .#zagreus

# Verbose errors when evaluation fails
sudo nixos-rebuild switch --flake .#zagreus --show-trace

# Validate the flake (eval + checks, incl. formatting). Run before committing.
nix flake check

# Format the whole tree (nixfmt-rfc-style, via treefmt)
nix fmt

# Dev shell: linters, formatter, lefthook, sops. Auto-loads via .envrc + direnv.
nix develop
deadnix .              # report dead/unused Nix code
statix check           # lint Nix antipatterns
lefthook run pre-commit   # run the git hooks manually (uses staged files)

# Update dependencies — do this in ITS OWN commit (see below)
nix flake update            # all inputs
nix flake update nixpkgs    # a single input
```

Rollback (independent of git): `sudo nixos-rebuild switch --rollback`, or pick an
older generation in the boot menu. Git versions the *source*; NixOS generations
version the *running system* — use both.

## Non-negotiable rules

1. **`git add` new files before rebuilding.** In a flake repo, Nix only sees
   files in the git working tree. A new `.nix` file you haven't staged **does not
   exist** to `nixos-rebuild` (you'll get "path does not exist" / "does not
   contain a flake.nix"). Run `git add -A` (or `--intent-to-add`) first.
2. **Never `.gitignore` `*.nix`, `flake.lock`, or `hardware-configuration.nix`.**
   Ignored ⇒ invisible to evaluation. `.gitignore` stays minimal on purpose.
3. **Always commit `flake.lock`.** It pins every input and is the entire
   reproducibility guarantee.
4. **Dependency bumps go in their own commit.** Never mix a `nix flake update`
   with a config change — a broken upgrade must stay bisectable/revertable.
5. **Secrets: never commit plaintext.** Only encrypted files under `secrets/` are
   committed; edit them via `sops`. See `secrets/README.md`.
6. **Do not run `nixos-rebuild switch` unprompted.** Propose the change and let
   the human apply it. `nixos-rebuild build` for verification is fine.
7. **`hardware-configuration.nix` is HAND-MERGED — never regenerate over it.**
   Two physical machines share `hosts/zagreus/` (AMD HP laptop + Intel SK
   hynix), so this file is the *union* of both: `by-label` filesystems, both
   machines' initrd modules, both CPU vendors' microcode. Running
   `nixos-generate-config --show-hardware-config > …` over it describes only the
   machine you ran it on and leaves the other unbootable. The
   `hardware-config-is-real` check fails on `by-uuid` for exactly this reason.
   To add hardware for a machine, generate to a scratch path and merge in only
   what is missing — see `docs/INSTALL.md` step 5. Anything you chose
   deliberately still belongs in `hosts/<host>/default.nix` or a module.
   `statix.toml` skips linting it, but `nix fmt` still formats it and the
   `formatting` check still requires that, so run `nix fmt` after editing.
   Drop the generator's unused `pkgs` argument, which
   `deadnix --fail` rejects in the pre-commit hook.

8. **OpenTofu only, never Terraform.** Use `tofu` for every
   infrastructure-as-code command. Never install, call or script `terraform`:
   on these machines it is a shim that prints "use tofu" and exits 1 (see
   `modules/home/dev.nix`; the `no-terraform` check enforces it).

## Project structure

```
flake.nix                     Entry point: inputs + nixosConfigurations + fmt/checks
flake.lock                    Pinned inputs (committed)
treefmt.nix                   nixfmt-rfc-style config for `nix fmt`
lefthook.yml                  pre-commit/pre-push linters (nixfmt/deadnix/statix, flake check)
statix.toml                   statix lint config (ignores generated hardware configs)
.githooks/                    committed git hooks (commit-msg, pre-commit, pre-push)
scripts/                      helper scripts (commit-msg.sh: Conventional Commits check;
                              check-age-key.sh: personal age key vs the .sops.yaml anchor)
.sops.yaml                    sops recipients + creation rules
hosts/common/
  default.nix                 Everything both machines share: modules, user, home-manager, backup repo
  hardware-configuration.nix  Hand-merged union of BOTH machines (see rule 7) — never regenerate over it
hosts/<host>/
  default.nix                 Only what distinguishes the machine: hostname, password secret, prune
modules/nixos/                System modules — core (baseline, always imported via default.nix)
                              + opt-in profiles: desktop (Hyprland), stylix (theming),
                              laptop (bt/fw/backlight), power (battery thresholds, lid,
                              opt-in hibernation, remoteAccess — docs/POWER.md),
                              containers (docker), remote (SSH + Sunshine over the
                              Netbird overlay — docs/REMOTE.md),
                              audio (Ableton), gaming (Steam/Proton)
modules/home/                 home-manager modules: shell, cli, terminal, editor,
                              browsers, office, proton, media, comms, git, dev, hyprland,
                              blender (Blender + the MCP bridge — docs/BLENDER.md),
                              battery (low-battery toasts, thresholds from my.power),
                              orgs (the `my.orgs` declaration) + org (workspaces
                              and the `org` launcher built from it) + herdr
                              (one persistent multiplexer session per org)
pkgs/<name>/package.nix       Packages not in nixpkgs, pinned here and pulled in with
                              `pkgs.callPackage` from the module that needs them
                              (mcp-for-blender: the Blender MCP server + its addon).
                              Check `nix eval --raw nixpkgs#<name>.version` first and
                              delete the directory if it ever lands upstream.
home/<user>/                  Per-user home-manager config (identity)
secrets/common/               Encrypted, readable by every machine (restic creds must be)
secrets/<host>/               Encrypted to that machine + you only — see secrets/README.md
docs/                         Workflows a human follows, not module rationale
                              (INSTALL.md, ABLETON.md, ORGS.md, GAMING.md,
                              MUSIC.md, BACKUP.md, POWER.md, REMOTE.md, GATHR.md,
                              BLENDER.md,
                              ZAGREUS.md — the non-declarative half of bringing a
                              host online, and the template for machine #3).
                              A module comment explains
                              why a line of Nix exists; a doc explains what to do
                              on a new machine. Link the doc from the module.
```

`flake.nix` exposes a `mkHost` helper that wires home-manager + sops-nix + stylix
once; `modules/nixos/default.nix` is the baseline (core only), and each host opts
into desktop/laptop/containers/stylix by importing them. This keeps a future
headless host from pulling in a desktop stack.

Add these directories only when you actually need them (YAGNI): `overlays/`
(nixpkgs overlays), `lib/` (helper functions). Document new top-level dirs here.
`pkgs/` exists now — see above; there is deliberately no overlay wiring it into
`pkgs.*`, because one `callPackage` at the single use site is less machinery
than an overlay threaded through `mkHost`.

**Adding a host:** create `hosts/<name>/default.nix` importing `../common`, set
its `networking.hostName`, declare its `sebastianstupak-hash` secret, then add
`<name> = mkHost ./hosts/<name>;` under `nixosConfigurations` in `flake.nix`.
Enrol its host key in `.sops.yaml` **before its first boot** — see
"The lockout" in `secrets/README.md`.
**Adding a user:** create `home/<name>/` and reference it from the host's
`home-manager.users.<name>`.

**Own options live under `my.*`.** When a module needs configuration that is
*data about this person* rather than mechanism — the list of calendar feeds, say
— it declares a typed `options.my.<thing>` and the value is set in
`home/<user>/default.nix`. Two modules needing the same derived path (a bar
script and the syncer that feeds it) share it through an `internal = true`
option instead of repeating the string. Keep the namespace shallow and
documented in the module that declares it; see `my.calendars` in
`modules/home/calendar.nix`.

## Code style

- Format with `nix fmt` (nixfmt-rfc-style) before every commit; `nix flake check`
  enforces it.
- Prefer explicit `pkgs.<name>` references. `with pkgs;` is acceptable **only**
  tightly scoped around a package list (e.g. `environment.systemPackages`), never
  around module logic.
- Comment *why*, not *what*: hardware quirks, workarounds, why an input is pinned.
  One header comment per module stating its purpose.
- Keep modules small and single-purpose. If a file sprawls, split it.
- `deadnix .` and `statix check` should be clean before committing (the hooks
  enforce this on NixOS).

## Linting & git hooks

Hooks are **committed** in `.githooks/` and activated with a repo-local
`core.hooksPath` (so they run identically on Windows and NixOS, independent of any
global git-hook setup). The Nix tools come from the dev shell (`flake.nix` →
`devShells.default`).

- **Wire them up (once, per checkout):** `direnv allow` (nix-direnv, via `.envrc`)
  or `nix develop` — the dev shell's `shellHook` runs `git config core.hooksPath
  .githooks`. Off-Nix (e.g. Windows) run that one command manually.
- **commit-msg:** rejects AI co-author trailers, then enforces Conventional
  Commits via `scripts/commit-msg.sh` (pure bash — always runs). See below.
- **pre-commit** → lefthook: `nixfmt` (formats staged `*.nix`, restages),
  `deadnix --fail`, `statix check`, plus `age-key` on commits touching
  `secrets/` or `.sops.yaml`. **pre-push** → lefthook: `nix flake check`.
- **`.sops.yaml` is the source of truth for the personal age key.** Its
  `&sebastianstupak` anchor is the public half every secret is encrypted to,
  and `scripts/check-age-key.sh` fails a commit when the key on this machine
  derives to something else. The private half lives in several places by
  design, so they can diverge — which has happened twice. When they disagree,
  replace the key, never the anchor: the files are already encrypted to it.
  Not a flake check, because the key lives outside the repo and the sandbox.
- Each lefthook job is **guarded** — it no-ops (exit 0) when its tool isn't on
  PATH (e.g. a Windows checkout without Nix), so hooks never block a commit
  off-NixOS. When the tool is present, its real failure blocks the commit/push.
- **`nix flake check`** also validates the generated Hyprland config: the
  `hyprland-config` check runs `Hyprland --verify-config` on it (catches bad
  binds/dispatchers). Note: the home-manager hyprland module defaults to a Lua
  config on `stateVersion >= 26.05` and its Lua serializer mangles hyprlang
  strings — we pin `configType = "hyprlang"` in `modules/home/hyprland.nix`.
- **Editing `lefthook.yml`:** keep every `run:` a single line with **no embedded
  quotes** — lefthook's Windows arg-parser mangles quoted/multiline commands.
- **Bypass once:** `git commit --no-verify` (or `LEFTHOOK=0` to skip only lefthook).

## Commit & PR conventions

Commit messages follow **Conventional Commits** (enforced by the commit-msg hook):

```
<type>(<optional-scope>)<optional-!>: <description>
```

- **types:** `feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`, `build`,
  `ci`, `chore`, `revert`. `!` marks a breaking change. Subject ≤ 72 chars.
- **scope** is optional; use the area touched — e.g. `(home)`, `(hosts)`,
  `(modules/nixos)`, `(secrets)`, `(flake)`.
- Examples: `feat(home): add zsh with starship prompt` ·
  `fix(zagreus): correct EFI mount point` · `chore: nix flake update`.
- Small, atomic commits; one logical change each. Commit **before** you `switch`
  so a good generation maps to a known commit.
- Lockfile bumps are standalone commits (rule 4) — e.g. `chore: nix flake update`.
- Solo workflow: a branch + `nixos-rebuild build` + `nix flake check`, then merge
  to `main`, is encouraged for anything risky.

## Verifying a change

Agents cannot boot this machine. To verify without applying:

```bash
nix flake check                              # eval + formatting
nixos-rebuild build --flake .#zagreus    # full build, no activation
nixos-rebuild build --flake .#hestia        # the other machine — check BOTH
```

Report the actual output. If a build fails, include the error (add `--show-trace`)
— don't claim success without evidence.
