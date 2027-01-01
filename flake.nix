{
  description = "sebastianstupak's NixOS configuration (flake-based, single-host laptop)";

  inputs = {
    # Track the current stable release. Bump deliberately with `nix flake update`
    # in its own commit (see AGENTS.md). Switch to nixos-unstable for freshness.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    # Unstable, used for EXACTLY ONE PACKAGE and only because the stable channel
    # is shipping a vulnerable one.
    #
    # netbird in nixos-26.05 is 0.71.4 — not merely stale, but affected by three
    # HIGH advisories: GHSA-qcpp-8vwj-hhwr (local privilege escalation via an
    # unauthenticated IPC socket, fixed 0.76.0), GHSA-xmg2-v32j-x2hf (SSH config
    # `Match` line injection via a peer's FQDN, fixed 0.74.7) and
    # GHSA-jxxc-7jxf-v8hm (vulnerable x/crypto/ssh paths, fixed 0.74.4), plus
    # GHSA-7wwh-vfq4-v488 (netstack SOCKS5 bound to 0.0.0.0).
    #
    # The FQDN-injection one is the reason this could not wait: peers other
    # people control are joining this network, and that advisory is precisely
    # "a hostile peer hostname rewrites your SSH config".
    #
    # A `nix flake update` does NOT fix it. The nixos-26.05 BRANCH still carries
    # 0.71.4 today, so bumping the lock changes nothing — which is why this is
    # an extra input rather than a lockfile bump. Scoped to one package via
    # services.netbird.package (modules/nixos/netbird.nix); nothing else in the
    # system is built from unstable.
    #
    # REMOVE THIS once nixos-26.05 carries >= 0.76.1: drop the input, drop the
    # `package` line in modules/nixos/netbird.nix, and check with
    #   nix eval --raw github:NixOS/nixpkgs/nixos-26.05#netbird.version
    nixpkgs-netbird.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    # Unstable, for claude-code ONLY. nixos-26.05 ships 2.1.223; Remote Control
    # (sessions created from claude.ai/code or the phone, which the nettify
    # profile relies on) refuses to start below 2.1.228 and tells you to run
    # `claude update` — advice a Nix install cannot take, because the binary
    # lives in the read-only store.
    #
    # As with netbird, a `nix flake update` does NOT fix it: the nixos-26.05
    # BRANCH still carries 2.1.223, so bumping the lock changes nothing. Hence
    # an extra input rather than a lockfile bump. Scoped to the one package via
    # the wrapper's exec in modules/home/claude-code-profiles.nix.
    #
    # Claude Code releases several times a week and stable will lag it by a
    # whole release cycle, so expect this input to stay. REMOVE IT only if
    # nixos-26.05 ever catches up — check with
    #   nix eval --raw github:NixOS/nixpkgs/nixos-26.05#claude-code.version
    nixpkgs-claude-code.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Secrets management. Encrypted files under secrets/ are committed; they are
    # decrypted at activation time into /run/secrets. See secrets/README.md.
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Formatter runner: drives `nix fmt` and the `formatting` flake check.
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # System-wide theming (base16 scheme -> GTK/Qt/terminal/editor/bar/etc).
    # Pin to the release branch matching nixpkgs, or targets drift against
    # option renames (e.g. regreet moving under services.displayManager).
    stylix = {
      url = "github:nix-community/stylix/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Declarative Firefox/LibreWolf add-ons (rycee's NUR firefox-addons set).
    firefox-addons = {
      url = "gitlab:rycee/nur-expressions?dir=pkgs/firefox-addons";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Terminal multiplexer the org workspaces run their agents in. Upstream
    # ships its own flake, so this is its package rather than one we maintain.
    #
    # Pinned to a RELEASE TAG, not a branch, unlike every other input here. This
    # process owns live session state — panes, layouts, running agents — and a
    # `nix flake update` that quietly moved it to a main-branch commit would
    # restart the server under work in progress. Bumping it is a deliberate edit
    # of the tag below, which also keeps it a standalone commit (AGENTS.md rule
    # 4) with a changelog entry to read first.
    #
    # It does NOT follow our nixpkgs: it builds against its own pinned unstable
    # with a rust-overlay toolchain, and forcing follows would break that build
    # the same way it does for ableton-linux below.
    herdr.url = "github:herdrdev/herdr/v0.9.1";

    # gathr: the multi-org chat cockpit, written for this machine. Its own repo
    # so it has its own CI and release history, and so a broken commit there
    # cannot break this config until the lock is bumped deliberately.
    #
    # This one DOES follow our nixpkgs: it is a plain buildGoModule with no
    # pinned toolchain of its own, so sharing nixpkgs avoids evaluating a second
    # copy for no benefit.
    # TEMP(gathr-empty-repo): commented out because github:sebastianstupak/gathr
    # is currently an empty repository, so this input 409s and the whole flake
    # refuses to evaluate — nothing can be built at all. Push an initial commit
    # there, then uncomment this and the two other TEMP(gathr-empty-repo) sites
    # (modules/home/default.nix, home/sebastianstupak/default.nix).
    # gathr = {
    #   url = "github:sebastianstupak/gathr";
    #   inputs.nixpkgs.follows = "nixpkgs";
    # };

    # Ableton Live + Push on Linux (patched Wine + PipeASIO + Link). Deliberately
    # NOT following our nixpkgs — its patched Wine is built against its own pinned
    # nixos-unstable; forcing follows would break that build. See modules/nixos/audio.nix.
    ableton-linux.url = "github:shibco/ableton-linux";

    # multica-claude-node: the chezmoi source that owns every Multica agent
    # node's config (mcn-daemon@ units, watchdog, mcn-doctor, mcn-usage, the
    # Claude settings keys it pins). Not a flake: only its files are read, by
    # modules/home/multica-claude-node.nix, which runs its nixos/apply.sh from
    # this store path on activation.
    #
    # PRIVATE AND MESH-ONLY. git.datadir.dev answers only over the NetBird mesh
    # and needs a forge login (netrc / credential helper), so evaluating this
    # flake — any build, any `nix flake update` — needs both. The lock pins it,
    # so an already-fetched revision builds from the store without the mesh.
    multica-claude-node = {
      url = "git+https://git.datadir.dev/datadir/multica-claude-node.git";
      flake = false;
    };

    # datadir/infrastructure, for keeper-local's NixOS module only
    # (agents/keeper/nixos/module.nix): agents use an OpenBao secret without
    # seeing it. Not a flake: hosts/zagreus imports the module file from this
    # store path. Same access rules as multica-claude-node (mesh + forge login).
    #
    # Tracks `main`; bump with `nix flake update datadir-infra` in its own
    # commit. The module, its allowlist (policy.yml) and package are reviewed
    # there under CODEOWNERS, never copied here.
    datadir-infra = {
      url = "git+https://git.datadir.dev/datadir/infrastructure.git?ref=main";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      sops-nix,
      treefmt-nix,
      stylix,
      ...
    }@inputs:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};

      # nixfmt (RFC 166) via treefmt (see treefmt.nix).
      treefmtEval = treefmt-nix.lib.evalModule pkgs ./treefmt.nix;

      # Build a NixOS system from a host module. Shared modules (home-manager,
      # sops-nix) are wired in once here, and `inputs` is threaded to every
      # module via specialArgs. Add a machine by dropping a hosts/<name>/ dir
      # and one line under nixosConfigurations below.
      mkHost =
        hostModule:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = { inherit inputs; };
          modules = [
            hostModule
            home-manager.nixosModules.home-manager
            sops-nix.nixosModules.sops
            stylix.nixosModules.stylix
          ];
        };
    in
    {
      nixosConfigurations = {
        # nixos-rebuild switch --flake .#zagreus
        zagreus = mkHost ./hosts/zagreus; # AMD HP laptop
        hestia = mkHost ./hosts/hestia; # Intel, SK hynix PC801
      };

      # `nix fmt` — format the whole tree with nixfmt (RFC 166).
      formatter.${system} = treefmtEval.config.build.wrapper;

      # `nix flake check` runs these.
      checks.${system} = {
        # verifies everything is formatted
        formatting = treefmtEval.config.build.check self;

        # No sandbox user reaches the person's ssh keys, ssh agent, secrets or
        # sudo, or another sandbox, and its user units run with nobody logged
        # in (modules/nixos/sandbox-users.nix). Boots a small VM; needs KVM.
        agent-isolation = pkgs.testers.runNixOSTest ./tests/agent-isolation.nix;

        # Dry run of the zagreus switch without desktop or secrets: the sandbox
        # and home-manager templates, multica-claude-node activation and the
        # real keeper-local module, with two sandboxes. Needs KVM.
        sandbox-switch = pkgs.testers.runNixOSTest (import ./tests/sandbox-switch.nix { inherit inputs; });

        # pkgs/multica-cli.nix pins the same Multica CLI release and sha256 as
        # multica-claude-node's node.yaml, so agent nodes on NixOS and elsewhere
        # run one version. Bump both together.
        multica-cli-pin =
          let
            cli = pkgs.callPackage ./pkgs/multica-cli.nix { };
          in
          pkgs.runCommand "multica-cli-pin" { } ''
            yaml=${inputs.multica-claude-node}/home/.chezmoidata/node.yaml
            grep -Eq '^    version: ${cli.version}$' "$yaml" \
              || { echo "multica-cli ${cli.version} differs from node.yaml multica.cli.version" >&2; exit 1; }
            grep -Eq '^      linux-amd64: ${cli.src.outputHash}$' "$yaml" \
              || { echo "multica-cli sha256 differs from node.yaml multica.cli.sha256.linux-amd64" >&2; exit 1; }
            touch $out
          '';

        # Validate the generated Hyprland config with Hyprland's own offline
        # checker — `--verify-config` parses and reports errors (unknown
        # dispatchers, bad binds, unclosed blocks) and exits non-zero on failure,
        # so a broken config fails `nix flake check` before it reaches the machine.
        hyprland-config =
          pkgs.runCommand "hyprland-verify-config" { nativeBuildInputs = [ pkgs.hyprland ]; }
            ''
              export HOME="$TMPDIR"
              export XDG_RUNTIME_DIR="$TMPDIR"
              Hyprland --config ${
                self.nixosConfigurations.zagreus.config.home-manager.users.sebastianstupak.xdg.configFile."hypr/hyprland.conf".source
              } --verify-config
              touch $out
            '';

        # Same idea for the launcher: fuzzel rejects unknown keys and malformed
        # colors, so validate the generated fuzzel.ini instead of finding out
        # when $mod+R silently does nothing.
        fuzzel-config = pkgs.runCommand "fuzzel-check-config" { nativeBuildInputs = [ pkgs.fuzzel ]; } ''
          export HOME="$TMPDIR"
          export XDG_RUNTIME_DIR="$TMPDIR"
          fuzzel --config ${
            self.nixosConfigurations.zagreus.config.home-manager.users.sebastianstupak.xdg.configFile."fuzzel/fuzzel.ini".source
          } --check-config
          touch $out
        '';

        # The pinned Multica CLI goes to zagreus only: hestia's copy is owned by
        # chezmoi, and a second owner would overwrite it on every switch. Assert
        # the activation step exists on one host and not the other, and that it
        # installs the pinned store path rather than whatever is on PATH.
        multica-cli-hosts =
          let
            hmOf = host: self.nixosConfigurations.${host}.config.home-manager.users.sebastianstupak;
            zagreus = hmOf "zagreus";
            hestia = hmOf "hestia";
            step = builtins.unsafeDiscardStringContext (zagreus.home.activation.multicaCli.data or "");
            pkg = "${zagreus.my.multica.cli.package}";
            pkgPath = builtins.unsafeDiscardStringContext pkg;
          in
          assert nixpkgs.lib.assertMsg (
            zagreus.home.activation ? multicaCli
          ) "zagreus lost its multicaCli activation step";
          assert nixpkgs.lib.assertMsg (
            !(hestia.home.activation ? multicaCli)
          ) "hestia must not install the Multica CLI (chezmoi owns it there)";
          assert nixpkgs.lib.assertMsg (nixpkgs.lib.hasInfix "${pkgPath}/bin/multica" step)
            "multicaCli does not copy the pinned package";
          pkgs.runCommand "multica-cli-hosts-check" { } ''
            got=$(${pkg}/bin/multica version)
            case "$got" in
              "multica ${zagreus.my.multica.cli.package.version} "*) ;;
              *) echo "pinned binary reports: $got" >&2; exit 1 ;;
            esac
            echo "  ok: zagreus installs multica ${zagreus.my.multica.cli.package.version}, hestia does not"
            touch $out
          '';

        # The org launcher recognises the windows it started by Wayland app-id,
        # a string it cannot derive from the terminal package (it is compiled
        # in). The package does declare the same id as StartupWMClass, so assert
        # the two agree. If the terminal renames its app-id in some future
        # release, this fails — instead of the launcher silently opening a
        # second terminal on every `org <name>`.
        org-terminal-class =
          let
            hm = self.nixosConfigurations.zagreus.config.home-manager.users.sebastianstupak;
          in
          pkgs.runCommand "org-terminal-class-check"
            {
              nativeBuildInputs = [ pkgs.gnugrep ];
            }
            ''
              cls=${nixpkgs.lib.escapeShellArg hm.my.orgLauncher.terminalClass}
              apps="${hm.my.orgLauncher.terminalPackage}/share/applications"

              test -d "$apps" || { echo "no desktop files in $apps" >&2; exit 1; }

              if ! grep -rqx "StartupWMClass=$cls" "$apps"; then
                echo "the terminal no longer declares StartupWMClass=$cls:" >&2
                grep -rh '^StartupWMClass=' "$apps" >&2 || echo "  (none at all)" >&2
                echo "update terminalClass in modules/home/org.nix to match." >&2
                exit 1
              fi
              echo "  ok: terminal app-id is $cls"
              touch $out
            '';

        # claude-code comes from unstable, but its wrapper prefixes
        # LD_LIBRARY_PATH, which every child inherits (MCP servers, Chromium).
        # A library there built against a newer glibc than the system's breaks
        # every stable program that loads it ("GLIBC_2.43 not found"). Assert
        # each library dir on that path links only the system glibc.
        claude-code-alsa =
          let
            hm = self.nixosConfigurations.zagreus.config.home-manager.users.sebastianstupak;
            sysPkgs = self.nixosConfigurations.zagreus.pkgs;
          in
          pkgs.runCommand "claude-code-alsa-check" { nativeBuildInputs = [ pkgs.gnugrep ]; } ''
            wrapper=${hm.my.claude.package}/bin/claude
            want=${sysPkgs.glibc}
            dirs=$(grep -o "LD_LIBRARY_PATH'\?:\?'\?[^ ]*" "$wrapper" | grep -o '/nix/store/[^:'"'"' ]*' | sort -u)
            test -n "$dirs" || { echo "no LD_LIBRARY_PATH entry found in $wrapper" >&2; exit 1; }
            for d in $dirs; do
              for lib in "$d"/*.so*; do
                [ -f "$lib" ] || continue
                for g in $(grep -ao '/nix/store/[a-z0-9]\{32\}-glibc-[0-9][0-9.-]*' "$lib" | sort -u); do
                  if [ "$g" != "$want" ]; then
                    echo "$lib links $g, but the system glibc is $want." >&2
                    echo "override that library from pkgs in modules/home/claude-code-profiles.nix." >&2
                    exit 1
                  fi
                done
              done
              echo "  ok: $d"
            done
            touch $out
          '';

        # OpenTofu only, never Terraform: on both machines `terraform` must be
        # the shim from modules/home/dev.nix and `tofu` the real tool. Runs the
        # installed home.path binaries, so a real terraform replacing the shim
        # (or tofu going missing) fails here instead of on the laptop.
        no-terraform =
          let
            homePath =
              host: self.nixosConfigurations.${host}.config.home-manager.users.sebastianstupak.home.path;
          in
          pkgs.runCommand "no-terraform-check" { } ''
            want='Terraform is not used here: use tofu (OpenTofu).'
            for hp in ${homePath "zagreus"} ${homePath "hestia"}; do
              for args in "" "version" "-help" "init -upgrade"; do
                # shellcheck disable=SC2086
                if err=$("$hp/bin/terraform" $args 2>&1 >/dev/null); then
                  echo "$hp/bin/terraform $args exited 0: not the shim" >&2
                  exit 1
                fi
                if [ "$err" != "$want" ]; then
                  echo "$hp/bin/terraform $args said: $err" >&2
                  exit 1
                fi
              done
              export HOME="$TMPDIR"
              ver=$("$hp/bin/tofu" version)
              case "$ver" in
                "OpenTofu v"*) ;;
                *) echo "$hp/bin/tofu version said: $ver" >&2; exit 1 ;;
              esac
              echo "  ok: $hp: terraform is the shim, $(echo "$ver" | head -n1)"
            done
            touch $out
          '';

        # The herdr wrapper rewrites ARGUMENTS rather than setting an
        # environment variable, which makes it easy to break: inject --session
        # into a subcommand and a working `herdr session list` becomes a usage
        # error. Drive the installed wrapper with the real binary swapped for a
        # stub that echoes its argv, so this asserts what would actually be run.
        #
        # Two lines are substituted: the binary, and the line that reads the
        # working directory. The org paths are absolute and under /home, which
        # the build sandbox cannot create, so the directory is injected rather
        # than moved into. Everything the substitution leaves alone — the
        # passthrough scan and the generated case arms — is the part that breaks.
        herdr-org-sessions =
          let
            hm = self.nixosConfigurations.zagreus.config.home-manager.users.sebastianstupak;
            inherit (nixpkgs) lib;
          in
          pkgs.runCommand "herdr-org-sessions-test" { nativeBuildInputs = [ pkgs.gnused ]; } ''
            printf '%s\n' '#!/bin/sh' 'printf herdr' 'for a in "$@"; do printf " %s" "$a"; done' 'printf "\\n"' > stub
            chmod +x stub
            sed -e "s|^real=.*|real=$PWD/stub|" \
                -e 's|^here=$(pwd -P)|here="$FAKE_PWD"|' \
                ${hm.my.herdr.package}/bin/herdr > wrapper
            chmod +x wrapper
            grep -q 'here="\$FAKE_PWD"' wrapper || { echo "the cwd line moved; update this check" >&2; exit 1; }

            fail() { echo "FAIL: $1" >&2; exit 1; }
            expect() { # <cwd> <expected> [args...]
              FAKE_PWD="$1"; want="$2"; shift 2
              export FAKE_PWD
              got=$(./wrapper "$@")
              [ "$got" = "$want" ] || fail "in $FAKE_PWD with [$*]: expected '$want', got '$got'"
            }

            org=${lib.escapeShellArg hm.my.orgs.datadir.directory}
            other=${lib.escapeShellArg hm.my.orgs.bunny.directory}

            expect "$org"          "herdr --session datadir"
            expect "$org/deep/x"   "herdr --session datadir"
            expect "$other"        "herdr --session bunny"
            expect "$org-other"    "herdr"
            expect /tmp            "herdr"
            expect "$org" "herdr session list"                  session list
            expect "$org" "herdr status"                        status
            expect "$org" "herdr server stop"                   server stop
            expect "$org" "herdr --session other"               --session other
            expect "$org" "herdr --remote host"                 --remote host
            expect "$org" "herdr --version"                     --version
            expect "$org" "herdr --session datadir --handoff"   --handoff
            echo "  ok: wrapper injects the org session and passes subcommands through"
            touch $out
          '';

        # The global commit-msg policy (modules/home/git-hooks.nix) rewrites and
        # rejects commit messages, so a regression either mangles real messages
        # or silently lets attribution through. Drive the installed hook via
        # actual `git commit` runs in throwaway repos rather than calling the
        # script directly — that also exercises the dispatcher's delegation.
        git-hook-policy =
          pkgs.runCommand "git-hook-policy-test"
            {
              nativeBuildInputs = [
                pkgs.git
                pkgs.coreutils
              ];
            }
            ''
              export HOME="$TMPDIR"
              hooks="${
                self.nixosConfigurations.zagreus.config.home-manager.users.sebastianstupak.xdg.configFile."git/hooks/commit-msg".source
              }"

              git config --global user.email t@example.com
              git config --global user.name tester
              git config --global init.defaultBranch main
              git config --global commit.gpgsign false

              # Install the dispatcher the way it is really used — as a global
              # core.hooksPath — rather than copying it into .git/hooks. Copying it
              # there makes it its own delegation target and it recurses.
              mkdir -p "$TMPDIR/globalhooks"
              install -m755 "$hooks" "$TMPDIR/globalhooks/commit-msg"
              git config --global core.hooksPath "$TMPDIR/globalhooks"

              fresh() {
                rm -rf "$TMPDIR/r"; mkdir -p "$TMPDIR/r"; cd "$TMPDIR/r"
                git init -q .
                echo x > f; git add f
              }

              fail() { echo "FAIL: $1" >&2; exit 1; }

              # --- 1. attribution trailer is stripped, commit still succeeds ---
              fresh
              printf 'feat: thing\n\nCo-Authored-By: Claude Opus 5 <noreply@anthropic.com>\n' > m
              git commit -q -F m || fail "trailer-only message should commit"
              got="$(git log -1 --pretty=%B)"
              case "$got" in *Co-Authored-By*) fail "trailer survived: $got";; esac
              case "$got" in *"feat: thing"*) : ;; *) fail "subject lost: $got";; esac
              echo "  ok: Co-Authored-By stripped, subject preserved"

              # --- 2. Claude-Session and Generated with are stripped too ---
              fresh
              printf 'fix: y\n\n🤖 Generated with [Claude Code](https://claude.com)\nClaude-Session: https://x\n' > m
              git commit -q -F m || fail "generated-with message should commit"
              got="$(git log -1 --pretty=%B)"
              case "$got" in *Generated*|*Claude-Session*) fail "not stripped: $got";; esac
              echo "  ok: Generated-with / Claude-Session stripped"

              # --- 3. a prose mention is REJECTED, not silently rewritten ---
              fresh
              printf 'feat: ask claude about it\n' > m
              if git commit -q -F m 2>/dev/null; then fail "prose mention should be rejected"; fi
              test -z "$(git log --oneline 2>/dev/null)" || fail "commit was created despite rejection"
              echo "  ok: prose mention rejected"

              # --- 4. case-insensitivity ---
              fresh
              printf 'chore: bump ANTHROPIC sdk\n' > m
              if git commit -q -F m 2>/dev/null; then fail "uppercase mention should be rejected"; fi
              echo "  ok: rejection is case-insensitive"

              # --- 5. an ordinary message is untouched, byte for byte ---
              fresh
              printf 'refactor(core): split the parser\n\nBody line.\n\nCo-Authored-By: Ada <ada@example.com>\n' > m
              git commit -q -F m || fail "clean message should commit"
              got="$(git log -1 --pretty=%B)"
              case "$got" in *"Co-Authored-By: Ada"*) : ;; *) fail "human co-author was stripped: $got";; esac
              case "$got" in *"Body line."*) : ;; *) fail "body lost: $got";; esac
              echo "  ok: unrelated message and human co-author preserved"

              # --- 6. dispatcher delegates to a repo-local hook ---
              # printf, not a heredoc: this is inside a Nix indented string,
              # which would keep the body's relative indentation and break the
              # shebang.
              fresh
              mkdir -p .git/hooks
              printf '%s\n' '#!/bin/sh' 'grep -q FORBIDDEN "$1" && exit 1' 'exit 0' \
                > .git/hooks/commit-msg
              chmod +x .git/hooks/commit-msg
              printf 'feat: FORBIDDEN token\n' > m
              if git commit -q -F m 2>/dev/null; then fail "delegated hook should have rejected"; fi
              echo "  ok: dispatcher delegates to a repo-local hook"

              # ...and the delegate still runs for messages the policy allows.
              printf 'feat: allowed token\n' > m
              git commit -q -F m || fail "clean message should pass both policy and delegate"
              echo "  ok: delegation does not block clean commits"

              # --- 7. self-delegation must not recurse ---
              # Put the dispatcher at the repo hook path too; the guard should stop
              # it re-entering itself instead of hanging.
              fresh
              mkdir -p .git/hooks
              install -m755 "$hooks" .git/hooks/commit-msg
              printf 'feat: safe subject\n' > m
              timeout 30 git commit -q -F m || fail "self-delegation recursed or failed"
              echo "  ok: self-delegation guard holds"

              # --- 8. the rest of the vendor list, and the giveaway phrases ---
              for bad in \
                "feat: port to the openai sdk" \
                "fix: apply the copilot suggestion" \
                "docs: ai-generated reference notes" \
                "chore: changelog written by an AI"
              do
                fresh
                printf '%s\n' "$bad" > m
                if git commit -q -F m 2>/dev/null; then fail "should have been rejected: $bad"; fi
              done
              echo "  ok: openai / copilot / ai-generated / written-by-an-AI rejected"

              # --- 9. words that must NOT trip it ---
              # This hook runs in every repo on the machine, so a false positive
              # blocks unrelated work. These three are the ones deliberately left
              # out of the vendor list; if someone adds them, this fails.
              for good in \
                "fix(ui): restore the cursor position after a reflow" \
                "feat(net): add a gemini protocol client" \
                "refactor: rename the llm helper module"
              do
                fresh
                printf '%s\n' "$good" > m
                git commit -q -F m || fail "false positive on: $good"
              done
              echo "  ok: cursor / gemini / llm are not false positives"

              # --- 9b. a vendor name inside a PATH or IDENTIFIER is a
              # reference, not attribution, and must not block the commit.
              # Without this the repo cannot describe its own files.
              for good in \
                "docs: update CLAUDE.md with the new steps" \
                "refactor(home): rename claudeProfile to something clearer" \
                "fix(home): typo in modules/home/claude-code.nix" \
                "feat(home): the \`claude\` wrapper picks a profile per directory" \
                "chore: bump claude_code_sdk to the current release"
              do
                fresh
                printf '%s\n' "$good" > m
                git commit -q -F m || fail "name-shaped mention should be allowed: $good"
              done
              echo "  ok: paths and identifiers naming a vendor are allowed"

              # ...and the carve-out must not swallow prose that happens to sit
              # near one. The vendor word here is bare, on its own line.
              fresh
              printf '%s\n\n%s\n' "docs: update CLAUDE.md" "Asked claude to write this bit." > m
              if git commit -q -F m 2>/dev/null; then fail "prose alongside a filename should still be rejected"; fi
              echo "  ok: prose is still rejected when a filename is also present"

              # --- 10. this repo's own hook agrees with the global policy ---
              # .githooks/commit-msg shadows the global hook inside this repo
              # (core.hooksPath), so it carries its own copy of the word list.
              # Two copies drift. Run both against the same messages and require
              # the same verdict.
              #
              # Scope is the MENTION rule only. The two differ on attribution
              # trailers by design: the global policy strips them and lets the
              # commit through, the repo hook refuses — a hook that rewrites what
              # you wrote is worth having in exactly one place.
              rm -rf "$TMPDIR/p"; mkdir -p "$TMPDIR/p"
              cp -r ${self}/.githooks "$TMPDIR/p/.githooks"
              cp -r ${self}/scripts "$TMPDIR/p/scripts"
              chmod -R u+w "$TMPDIR/p"
              cd "$TMPDIR/p"
              git init -q .

              verdict() { # <hook> <message>; prints pass|reject
                printf '%s\n' "$2" > msg
                if bash "$1" msg > /dev/null 2>&1; then echo pass; else echo reject; fi
              }

              for msg in \
                "feat: port to the openai sdk" \
                "fix: apply the copilot suggestion" \
                "chore: bump the anthropic client" \
                "docs: ai-generated reference notes" \
                "feat: ask claude about it" \
                "fix(ui): restore the cursor position after a reflow" \
                "feat(net): add a gemini protocol client" \
                "docs: update CLAUDE.md with the new steps" \
                "refactor(home): rename claudeProfile to something clearer" \
                "fix(home): typo in modules/home/claude-code.nix" \
                "refactor(core): split the parser"
              do
                g="$(verdict "$TMPDIR/globalhooks/commit-msg" "$msg")"
                r="$(verdict "$TMPDIR/p/.githooks/commit-msg" "$msg")"
                if [ "$g" != "$r" ]; then
                  fail "hooks disagree on '$msg': global=$g repo=$r"
                fi
              done
              echo "  ok: repo hook and global policy agree on every mention"

              echo "all git-hook policy tests passed"
              touch $out
            '';

        # Waybar has no --verify-config equivalent (see `waybar --help`), and its
        # config is generated from Nix so it is JSON-valid by construction. The
        # part that can actually break is the hand-written CSS in
        # modules/home/waybar.nix: GTK does not abort on a bad rule, it logs to
        # stderr and skips it, so a typo silently drops styling rather than
        # failing. This runs the same GTK3 parser waybar itself uses and treats
        # any parsing-error as fatal.
        #
        # Built as a 20-line C program rather than via PyGObject on purpose: the
        # introspection route needs Gtk-3.0 plus a transitive typelib chain
        # (gdk-pixbuf, pango, atk, and xlib-2.0 from xorgproto) wired through
        # GI_TYPELIB_PATH, while linking gtk3 directly needs nothing but gtk3 —
        # which is already in the closure as a waybar dependency.
        # No ghostty-config check here, deliberately — it was tried and dropped.
        # `ghostty +validate-config` prints `invalid value "..."` and still exits
        # 0, so gating on it needs brittle stderr grepping, and it additionally
        # fails in a build sandbox because Stylix writes its theme into
        # ~/.config/ghostty/themes which does not exist there. A check that
        # either passes vacuously or fails spuriously is worse than none.

        # Regression guards for bugs this config actually shipped, not
        # hypothetical ones. Each assertion below corresponds to something that
        # was live and wrong, and that nothing else would have caught: the
        # generated JSON is valid either way, and waybar itself only logs a
        # warning and carries on.
        waybar-config = pkgs.runCommand "waybar-check-config" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          python3 - "${
            self.nixosConfigurations.zagreus.config.home-manager.users.sebastianstupak.xdg.configFile."waybar/config".source
          }" <<'PY'
          import json, sys

          cfg = json.load(open(sys.argv[1]))
          bar = cfg[0] if isinstance(cfg, list) else cfg
          fail = []

          # Keys that configure the BAR rather than name a module. Anything
          # else at top level is taken to be a module's config block.
          BAR_KEYS = {
              "layer", "position", "spacing", "height", "width", "margin",
              "margin-top", "margin-bottom", "margin-left", "margin-right",
              "output", "name", "mode", "exclusive", "passthrough", "ipc",
              "id", "start_hidden", "fixed-center", "gtk-layer-shell",
              "reload_style_on_change", "modules-left", "modules-center",
              "modules-right",
          }

          listed = {m for k in ("modules-left", "modules-center", "modules-right")
                    for m in bar.get(k, [])}
          blocks = {k for k in bar if k not in BAR_KEYS}

          # A config block for a module that is not on the bar is dead weight
          # that reads as live - exactly how a renamed module leaves its old
          # settings behind, silently doing nothing.
          orphans = sorted(blocks - listed)
          if orphans:
              fail.append(f"config blocks for modules not on the bar: {orphans}")

          # The volume bug, encoded. Wireplumber::handleScroll returns
          # AModule::handleScroll the moment either on-scroll key exists,
          # which skips its own max-volume clamp entirely - so setting these
          # silently reintroduces "scrolling goes past 100%".
          wp = bar.get("wireplumber", {})
          bad = sorted(k for k in wp if k.startswith("on-scroll"))
          if bad:
              fail.append(
                  f"wireplumber has {bad}: that bypasses the built-in volume "
                  "clamp (see Wireplumber::handleScroll). Use scroll-step."
              )
          if "max-volume" not in wp:
              fail.append("wireplumber has no max-volume; the ceiling is implicit")

          if fail:
              print("waybar config check FAILED:", file=sys.stderr)
              for f in fail:
                  print("  - " + f, file=sys.stderr)
              sys.exit(1)
          print("waybar config OK")
          PY
          touch $out
        '';

        # The placeholder hardware-configuration.nix booted this machine for
        # months purely because its label stubs happened to match the disk. Fail
        # loudly if one is ever committed again, rather than discovering it the
        # next time a partition is relabelled.
        # Two machines share hosts/zagreus/, so this check guards the two
        # ways that arrangement silently breaks.
        #
        # The UUID requirement here used to be inverted: it demanded by-uuid, on
        # the reasoning that labels break when a disk is relabelled. That was
        # right for one machine and wrong for two — a UUID identifies one
        # specific filesystem, so a shared hardware config addressed by UUID
        # boots exactly one of them and sends the other into an initrd rescue
        # shell. Labels are the only stable name both machines can share, and
        # they are set at mkfs time (docs/INSTALL.md step 3 verifies them).
        hardware-config-is-real = pkgs.runCommand "hardware-config-is-real" { } ''
          hw=${./hosts/common/hardware-configuration.nix}
          if grep -q PLACEHOLDER "$hw"; then
            echo "hosts/common/hardware-configuration.nix is still the placeholder." >&2
            echo "See docs/INSTALL.md step 5 — merge, do not replace." >&2
            exit 1
          fi
          if ! grep -q "by-label" "$hw"; then
            echo "hardware-configuration.nix does not address filesystems by LABEL." >&2
            echo "Two machines share this file; by-label is what lets one config boot both." >&2
            exit 1
          fi
          if grep -q "by-uuid" "$hw"; then
            echo "hardware-configuration.nix addresses a filesystem by UUID." >&2
            echo "A UUID names one specific filesystem, so this boots only one of the" >&2
            echo "two machines. This is almost always generated output copied over the" >&2
            echo "hand-merged file — see docs/INSTALL.md step 5." >&2
            exit 1
          fi
          touch $out
        '';

        waybar-style =
          pkgs.runCommand "waybar-check-style"
            {
              nativeBuildInputs = [
                pkgs.pkg-config
                pkgs.gcc
              ];
              buildInputs = [ pkgs.gtk3 ];
            }
            ''
              cat > cssck.c <<'EOF'
              #include <gtk/gtk.h>
              static int failed = 0;
              static void on_err(GtkCssProvider *p, GtkCssSection *s, GError *e, gpointer d) {
                (void)p; (void)d;
                g_printerr("CSS error at line %u: %s\n",
                           gtk_css_section_get_start_line(s) + 1, e->message);
                failed = 1;
              }
              int main(int argc, char **argv) {
                if (argc < 2) return 2;
                GtkCssProvider *p = gtk_css_provider_new();
                g_signal_connect(p, "parsing-error", G_CALLBACK(on_err), NULL);
                GError *err = NULL;
                gtk_css_provider_load_from_path(p, argv[1], &err);
                if (err) { g_printerr("load failed: %s\n", err->message); failed = 1; }
                return failed;
              }
              EOF
              gcc cssck.c -o cssck $(pkg-config --cflags --libs gtk+-3.0)

              # Prove the checker has teeth before trusting its verdict — an
              # always-passing check is worse than none.
              echo '#x { color: ; }' > bad.css
              if ./cssck bad.css; then
                echo "cssck accepted invalid CSS; the check is broken" >&2
                exit 1
              fi

              ./cssck ${
                self.nixosConfigurations.zagreus.config.home-manager.users.sebastianstupak.xdg.configFile."waybar/style.css".source
              }
              touch $out
            '';
      };

      # `nix develop` (or `direnv allow` via .envrc) — dev tooling for this repo:
      # the Nix linters/formatter, lefthook, and the secrets CLIs. The shellHook
      # activates the committed .githooks/ (idempotent, no-op outside a git repo).
      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
          # `nixfmt`, not `nixfmt-rfc-style`: as of 26.05 they are the same
          # derivation and the alias warns on every shell load.
          nixfmt # formatter (matches treefmt.nix / `nix fmt`)
          deadnix # find dead/unused Nix code
          statix # lint Nix antipatterns
          lefthook # git hooks runner (invoked by .githooks/)
          sops # edit encrypted secrets
          ssh-to-age # derive age keys from SSH keys
        ];
        shellHook = ''
          if [ -e .git ]; then
            git config core.hooksPath .githooks
          fi
        '';
      };
    };
}
