# Per-directory Claude Code profiles.
#
# A profile is a tree of repos that must run under a DIFFERENT Claude account
# from the rest of this machine: its own login and subscription, its own MCP
# servers, its own history and project state, its own CLAUDE.md. Claude Code
# keeps all of that under one directory, chosen by $CLAUDE_CONFIG_DIR, so a
# profile is really just "which config dir does `claude` use here".
#
# The enforcement is a WRAPPER on PATH named `claude`, not a direnv .envrc.
# Both can export the variable; only the wrapper cannot be bypassed by accident:
#
#   * direnv only loads the .envrc it finds in the directory you are standing
#     in. A repo at ~/dev/nettify/foo with its own .envrc (`use flake`,
#     which every Nix project here has) does NOT inherit the parent one unless
#     it remembers to call `source_up` — so the very repos the profile exists
#     for are exactly the ones that would silently fall back to the personal
#     login.
#   * .envrc also needs `direnv allow` re-run every time the file changes, and
#     a not-yet-allowed .envrc fails open: you get the default account with a
#     warning that is easy to scroll past.
#
# The wrapper decides from $PWD instead, so it is right in a subdirectory, in a
# script, in an editor terminal, and on the first run after a rebuild. Because
# it is the only `claude` installed (dev.nix deliberately does not install
# pkgs.claude-code), there is no second binary to reach around it.
#
# It also refuses to start on an account mismatch — see `accounts` below. That is
# the part that makes "separate subscription" a guarantee rather than a habit:
# logging into the work tree with the personal account stops being a thing you
# can do without noticing.
#
# Every org in `my.orgs` gets a profile automatically (see the `config` block at
# the bottom), rooted at the org's own directory. Declaring one by hand is for
# the extras — MCP servers, a pinned account, seed instructions.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.claude;
  homeDir = config.home.homeDirectory;

  # Unstable, for claude-code ONLY — stable is a release cycle behind and the
  # lag is what Remote Control's minimum version trips over. See the
  # `nixpkgs-claude-code` input in flake.nix for why a lockfile bump does not
  # help and why `claude update` is not an option on a Nix install.
  #
  # Imported rather than read off `.legacyPackages`, because claude-code is
  # UNFREE and that attrset carries no nixpkgs config: only the system's own
  # `nixpkgs.config` (modules/nixos/core.nix sets allowUnfree) permits it, and
  # reusing `pkgs.config` is what carries the allowance across the input
  # boundary. Without it evaluation fails with "Refusing to evaluate package
  # 'claude-code-…' because it has an unfree license" — the netbird input does
  # not hit this only because netbird is free.
  unstable = import inputs.nixpkgs-claude-code {
    inherit (pkgs.stdenv.hostPlatform) system;
    inherit (pkgs) config;
  };

  # The unstable claude-code, but with alsa-lib from THIS system's nixpkgs.
  # Its nixpkgs wrapper does `--prefix LD_LIBRARY_PATH : <alsa-lib>/lib`, and
  # every child of claude inherits that: MCP servers, and through them
  # Chromium. Unstable's alsa-lib is built against unstable's newer glibc, so a
  # stable program that loads libasound.so.2 from it (Chromium for the
  # Playwright MCP, ffmpeg, sox) dies with "GLIBC_2.43 not found". The reverse
  # direction is safe: a library built against an older glibc loads fine in a
  # process with a newer one, so stable alsa-lib works for claude itself too.
  # Same soname, so voice input is unaffected. Only the wrapper is rebuilt;
  # the claude binary is the same fixed-output fetch. The `claude-code-alsa`
  # flake check fails when the two glibcs drift apart again.
  claudeCode = unstable.claude-code.override { inherit (pkgs) alsa-lib; };

  # [ { name = "nettify"; value = <profile>; } ... ], the form every generator
  # below wants — each needs the attribute name as well as the value.
  named = lib.mapAttrsToList (name: profile: { inherit name profile; }) cfg.profiles;

  # Quoting note for every `case` pattern here: the literal prefix is quoted and
  # the glob is left outside it ("/path"/*), so a path is matched literally
  # while `*` still globs. Quoting the whole pattern would disable the glob;
  # quoting none of it would let a path metacharacter match something else.
  profileMatch = lib.concatMapStrings (
    { name, profile }:
    ''
      case "$here/" in
        ${lib.escapeShellArg profile.directory}/*)
          profile_name=${lib.escapeShellArg name}
          config_dir=${lib.escapeShellArg profile.configDir}
          want_accounts=${lib.escapeShellArg (lib.concatStringsSep " " profile.accounts)}
          ;;
      esac
    ''
  ) named;

  # Standing outside every profile tree, a profile's config dir inherited from
  # the environment is dropped rather than used. Without this, one `cd` out of
  # the work tree in a shell that still has the variable exported would put a
  # personal repo on the work subscription — the mistake this module exists to
  # prevent, in the other direction.
  profileConfigDirs = map ({ profile, ... }: profile.configDir) named;
  # With no profiles at all (a sandbox user, home/sandbox) there is nothing to
  # drop, and `:` keeps the wrapper's `else` branch valid shell.
  dropInheritedConfigDir =
    if profileConfigDirs == [ ] then
      ":"
    else
      ''
        case "''${CLAUDE_CONFIG_DIR:-}" in
          ${lib.concatMapStringsSep " | " lib.escapeShellArg profileConfigDirs})
            unset CLAUDE_CONFIG_DIR
            ;;
        esac
      '';

  claudeWrapper = pkgs.writeShellApplication {
    name = "claude";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      # Resolved, because the profile directories are written as real paths and
      # a symlinked cwd would otherwise miss every pattern.
      here=$(pwd -P)

      profile_name=""
      config_dir=""
      want_accounts=""

      ${profileMatch}
      if [ -n "$config_dir" ]; then
        mkdir -p "$config_dir"
        export CLAUDE_CONFIG_DIR="$config_dir"

        # Claude Code records the signed-in account in <config dir>/.claude.json.
        # An empty value means "never logged in here yet", which has to be
        # allowed or there would be no way to perform the first login.
        if [ -n "$want_accounts" ]; then
          have=""
          if [ -r "$config_dir/.claude.json" ]; then
            have=$(jq -r '.oauthAccount.emailAddress // empty' "$config_dir/.claude.json" 2>/dev/null || true)
          fi
          # Membership by `case` rather than a loop over an unquoted
          # $want_accounts: $have sits inside a quoted span of the pattern, so a
          # glob character in the stored address is matched literally instead of
          # matching whichever entry it happens to cover. Addresses cannot
          # contain a space, which is what makes the space-joined list safe to
          # search this way.
          allowed=no
          case " $want_accounts " in
            *" $have "*) allowed=yes ;;
          esac
          if [ -n "$have" ] && [ "$allowed" = no ]; then
            cat >&2 <<EOF
      claude: refusing to start — wrong account for the '$profile_name' profile.

        signed in: $have
        accepted:  $want_accounts
        config:    $config_dir

      Everything under this directory is meant to run on a subscription this
      profile owns. Sign the profile in again:

        cd $here && claude
        /login

      or, if the accepted list is the stale one, correct
      my.claude.profiles.$profile_name.accounts in nix-config.
      EOF
            exit 1
          fi
        fi
      else
      ${dropInheritedConfigDir}
      fi

      exec ${claudeCode}/bin/claude "$@"
    '';
  };

  profileType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        directory = lib.mkOption {
          type = lib.types.str;
          # Inherited from the org of the same name, so the two cannot drift.
          # They already drifted once, over a one-letter difference in how the
          # org's name was spelled: the profile pointed at one directory and the
          # org at another. That gives you a tree with the right Claude account
          # and the wrong commit identity, and a second tree with the reverse.
          # Both look fine until something is pushed. Naming the profile after
          # the org is now enough to keep them on one path; the fallback repeats
          # my.orgs' own default for a profile that is not an org.
          default = config.my.orgs.${name}.directory or "${homeDir}/dev/${name}";
          defaultText = lib.literalExpression ''config.my.orgs.‹name›.directory, or "''${config.home.homeDirectory}/dev/‹name›"'';
          example = "/home/alice/dev/acme";
          description = ''
            Absolute path of the tree this profile owns. `claude` started in
            this directory or anywhere below it uses this profile.

            Defaults to the directory of the org with the same name, so an org
            listed in `my.orgs` needs only `my.claude.profiles.<org> = { ... }`
            to get a profile rooted in the right place.
          '';
        };

        configDir = lib.mkOption {
          type = lib.types.str;
          default = "${homeDir}/.config/claude-code/${name}";
          defaultText = lib.literalExpression ''"''${config.home.homeDirectory}/.config/claude-code/<name>"'';
          description = ''
            Value of $CLAUDE_CONFIG_DIR for this profile: where its credentials,
            MCP servers, history and project state live. Deliberately NOT inside
            `directory` — that tree holds git repos, and an OAuth refresh token
            one `git add -A` away from a work remote is not a risk worth taking
            for tidiness.
          '';
        };

        accounts = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "alice@acme.com" ];
          description = ''
            Email addresses this profile may be signed in as. `claude` refuses
            to start in `directory` when the profile is signed into anything
            outside this list, which is what keeps the tree on the intended
            subscription.

            A list rather than one address because a profile can legitimately
            hold more than one login — a dedicated agent account and the
            operator's own, say. They share the one config dir, so this accepts
            several identities for the tree; it does not split the tree's
            history, memory or MCP state per account. What the check still
            guarantees is the thing it exists for: no account from outside the
            list, and no session outside `directory` on this subscription.

            Leave empty until the first login — there is nothing to compare
            against yet — then list the address(es) `/status` reports.
          '';
        };

        mcpServers = lib.mkOption {
          type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
          default = { };
          example = lib.literalExpression ''
            { linear = { type = "http"; url = "https://mcp.linear.app/mcp"; }; }
          '';
          description = ''
            MCP servers available to this profile and no other. They are merged
            into the profile's own .claude.json, so they are reachable from
            every repo under `directory` and invisible everywhere else on this
            machine — which is the scoping a per-project .mcp.json cannot give
            you across a whole tree of repos.

            Merged, not replaced: a server removed from here stays configured
            until `claude mcp remove <name>` is run inside the profile. That is
            on purpose — this activation must never delete a server added by
            hand.

            Remote servers still need an interactive OAuth handshake: run `/mcp`
            in the profile once to authorise.
          '';
        };

        instructions = lib.mkOption {
          type = lib.types.nullOr lib.types.lines;
          default = null;
          description = ''
            Seed contents for `''${directory}/CLAUDE.md`, written only when that
            file does not exist yet. Copied rather than symlinked into the store
            so it stays writable: this is a file both you and Claude Code (the
            `#` memory shortcut) append to as the conventions of the tree become
            clear, and a read-only symlink would break that.
          '';
        };
      };
    }
  );
in
{
  options.my.claude = {
    profiles = lib.mkOption {
      type = lib.types.attrsOf profileType;
      default = { };
      description = ''
        Claude Code profiles keyed by short name. See the header of
        modules/home/claude-code-profiles.nix for what a profile is and why the
        switching is done by a PATH wrapper.
      '';
    };

    package = lib.mkOption {
      internal = true;
      readOnly = true;
      type = lib.types.package;
      default = claudeCode;
      description = ''
        The claude-code package the `claude` wrapper execs. Exposed only so the
        `claude-code-alsa` flake check can inspect its LD_LIBRARY_PATH.
      '';
    };

    configDirs = lib.mkOption {
      internal = true;
      type = lib.types.listOf lib.types.str;
      description = ''
        Every Claude Code config dir on this machine: the default one plus one
        per profile. Shared with modules/home/claude-code.nix, which applies the
        notification channel and bell hook to each of them — a profile that had
        to be configured separately would quietly lose them.
      '';
    };
  };

  config = {
    # Every org gets a profile without having to ask for one. An org that is
    # worth a separate commit identity and a workspace is worth a separate
    # Claude account, and the alternative — declaring them one at a time — means
    # the newest org, the one you are least used to, is the one still running on
    # the default account.
    #
    # These merge with any hand-written entry of the same name rather than
    # replacing it, so an org can still add MCP servers, an account to pin, or
    # seed instructions. `my.orgs.<name>.claudeProfile = false` opts out.
    my.claude.profiles = lib.mapAttrs (_: _: { }) (
      lib.filterAttrs (_: org: org.claudeProfile) config.my.orgs
    );

    my.claude.configDirs = [ "${homeDir}/.claude" ] ++ profileConfigDirs;

    # The only `claude` on PATH. dev.nix installs no claude-code package of its
    # own; two would collide on bin/claude anyway, and the loser would depend on
    # profile ordering.
    home.packages = [ claudeWrapper ];

    home.activation.claudeCodeProfiles = lib.hm.dag.entryAfter [ "writeBoundary" ] (
      lib.concatMapStrings (
        { name, profile }:
        let
          seed =
            lib.optionalString (profile.instructions != null)
              # Written via a store file rather than a heredoc so the text cannot
              # be mangled by shell expansion on its way through activation.
              ''
                if [ ! -e ${lib.escapeShellArg "${profile.directory}/CLAUDE.md"} ]; then
                  install -m 644 ${pkgs.writeText "claude-md-${name}" profile.instructions} ${lib.escapeShellArg "${profile.directory}/CLAUDE.md"}
                  echo "claude-code: seeded ${profile.directory}/CLAUDE.md"
                fi
              '';

          mcp = lib.optionalString (profile.mcpServers != { }) ''
            tmp="$(mktemp)"
            if ${pkgs.jq}/bin/jq \
                 --argjson servers ${lib.escapeShellArg (builtins.toJSON profile.mcpServers)} \
                 '.mcpServers = ((.mcpServers // {}) + $servers)' \
                 "$state" > "$tmp" 2>/dev/null; then
              # Replace only on a clean parse+write. .claude.json also holds the
              # credentials pointer and every per-project setting for this
              # profile; a truncated one is a re-login and a lost history.
              if ! ${pkgs.diffutils}/bin/cmp -s "$state" "$tmp"; then
                mv "$tmp" "$state"
                echo "claude-code: ${name} mcp servers applied (${lib.concatStringsSep ", " (lib.attrNames profile.mcpServers)})"
              else
                rm -f "$tmp"
              fi
            else
              rm -f "$tmp"
              echo "claude-code: $state is not valid JSON; mcp servers left unset" >&2
            fi
          '';
        in
        ''
          mkdir -p ${lib.escapeShellArg profile.directory} ${lib.escapeShellArg profile.configDir}

          # Credentials live here. 0700 before anything is written into it, not
          # after — Claude Code creates .credentials.json 0600 itself, but the
          # directory listing should not be world-readable either.
          chmod 700 ${lib.escapeShellArg profile.configDir}

          state=${lib.escapeShellArg "${profile.configDir}/.claude.json"}
          [ -s "$state" ] || echo '{}' > "$state"

          # herdr's session hook, once per profile.
          #
          # Claude Code tells herdr which session a pane is running through a
          # SessionStart hook, and herdr persists that id — which is the only
          # reason a lost server can bring an agent BACK rather than hand over
          # an empty shell. The installer writes into $CLAUDE_CONFIG_DIR, so it
          # has to run once for every profile, and nothing was running it: the
          # hook existed only in ~/.claude and in whichever profile someone had
          # installed it from by hand.
          #
          # The cost of that gap, on 2026-11-10: of eight panes lost to the OOM
          # in modules/home/herdr.nix, the three under the profile that happened
          # to have the hook came back with their agents resumed, and the five
          # under profiles that did not came back as bare shells. Their session
          # ids were still on disk under $CLAUDE_CONFIG_DIR/projects and had to
          # be matched back to tabs by reading the transcripts.
          #
          # Idempotent — the installer reports "current" and rewrites nothing
          # when the hook is already at its latest version. Non-fatal, because a
          # profile that cannot take the hook is worth a warning and a working
          # activation, not a failed switch.
          CLAUDE_CONFIG_DIR=${lib.escapeShellArg profile.configDir} \
            ${lib.getExe config.my.herdr.package} integration install claude >/dev/null \
            || echo "claude-code: ${name} herdr session hook not installed" >&2

          ${mcp}
          ${seed}
        ''
      ) named
    );
  };
}
