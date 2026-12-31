# herdr, one persistent session per org.
#
# herdr is a terminal multiplexer built around coding agents: a background
# server holds the panes, a client attaches to render them. Closing the client —
# or the terminal window, or losing the session — leaves the panes running, and
# attaching again picks them up where they were. That is the whole reason it is
# here: an agent mid-task survives closing the window.
#
# Closing, reattaching and ending sessions from day to day: docs/ORGS.md.
#
# It already supports named sessions (`herdr --session <name>`), so separating
# the orgs needs no invention: each org gets a session named after it. What this
# module adds is not having to remember that. Running plain `herdr` anywhere
# under an org's directory attaches to that org's session; running it outside
# every org leaves the default session alone.
#
# The mechanism is the same PATH wrapper as modules/home/claude-code-profiles.nix
# — see that module's header for why a wrapper beats a direnv .envrc, which
# applies here unchanged. The difference is that herdr takes a flag rather than
# an environment variable, so the wrapper rewrites ARGUMENTS, and that has to be
# done carefully: `--session` is only meaningful on the bare launch form.
# `herdr session list`, `herdr status`, `herdr server stop` and every other
# subcommand must be passed through untouched, or the wrapper turns working
# commands into usage errors.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  herdrPkg = inputs.herdr.packages.${pkgs.stdenv.hostPlatform.system}.default;

  # Orgs with a directory to match against. Every org qualifies — unlike the
  # workspace rules, this needs no `workspaces`, because attaching to your own
  # session is useful whether or not the org has a screen of its own.
  named = lib.mapAttrsToList (name: org: { inherit name org; }) config.my.orgs;

  # Same quoting rule as the claude wrapper: the literal prefix is quoted and
  # the glob left outside it, so the path matches literally and `*` still globs.
  orgMatch = lib.concatMapStrings (
    { name, org }:
    ''
      case "$here/" in
        ${lib.escapeShellArg org.directory}/*) session=${lib.escapeShellArg name} ;;
      esac
    ''
  ) named;

  wrapper = pkgs.writeShellApplication {
    name = "herdr";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd # systemctl, to start the session unit below
    ];
    text = ''
      real=${lib.escapeShellArg "${herdrPkg}/bin/herdr"}

      # Only the bare launch form takes --session. Anything with a subcommand,
      # or that already selects a session or a remote, is passed straight
      # through — rewriting those would break them.
      #
      # The test is "did the caller pass a non-option argument": every
      # subcommand (session, status, server, api, pane, ...) starts with one,
      # and the launch form has none.
      passthrough=no
      for arg in "$@"; do
        case "$arg" in
          --session | --session=* | --remote | --remote=* | --machine | --machine=*)
            passthrough=yes
            ;;
          # Informational flags: answer and exit without touching a session.
          # Harmless either way, but `herdr --version` has no business starting
          # or resolving one.
          --version | -V | --help | -h | --default-config | --skill)
            passthrough=yes
            ;;
          -*) ;;
          *) passthrough=yes ;;
        esac
      done

      if [ "$passthrough" = yes ]; then
        exec "$real" "$@"
      fi

      # Resolved, because the org directories are written as real paths and a
      # symlinked cwd would miss every pattern.
      here=$(pwd -P)
      session=""
      ${orgMatch}

      if [ -n "$session" ]; then
        # Bring the session's server up as a USER UNIT before attaching, so
        # that herdr connects to an existing server instead of spawning one as
        # a child of this terminal. See herdr-session@.service below for why
        # that distinction is the whole point.
        #
        # Already running is a no-op, and failure is deliberately not fatal:
        # herdr still spawns its own server in that case, which is the old
        # fragile arrangement but strictly better than refusing to start. The
        # argv below is unchanged by this, which is what keeps the
        # `herdr-org-sessions` flake check meaningful.
        systemctl --user start "herdr-session@$session.service" >/dev/null 2>&1 || :
        exec "$real" --session "$session" "$@"
      fi

      # No org matched, so this is the unnamed default session. Deliberately
      # NOT given a unit: `herdr session list` shows the default session living
      # in the config root while named ones live under sessions/<name>, so
      # `--session default` would address a THIRD, empty session rather than
      # this one. The orgs are where the long-running agents are, and they are
      # covered above.
      exec "$real" "$@"
    '';
  };
in
{
  # Shared with modules/home/org.nix, which launches each org's terminal into
  # that org's session. It uses the WRAPPER rather than the bare binary so both
  # routes into herdr behave identically — one of them silently bypassing the
  # org logic is exactly the bug this option exists to prevent.
  options.my.herdr.package = lib.mkOption {
    internal = true;
    type = lib.types.package;
    description = "The `herdr` on PATH: upstream's binary behind the org-session wrapper.";
  };

  config = {
    my.herdr.package = wrapper;

    # The wrapper is the only `herdr` on PATH; the package itself is not
    # installed alongside it, because two would collide on bin/herdr and which
    # one won would depend on profile ordering.
    home.packages = [ wrapper ];

    # The session server as a unit of its own, rather than a child of whichever
    # terminal happened to start it.
    #
    # This is what makes the promise in this module's header actually hold.
    # herdr already splits a long-lived server holding the panes from a client
    # that renders them — but the server is spawned BY the first client, so it
    # inherits that terminal's systemd scope and cgroup. Everything that kills
    # the scope kills the server, and "the window went away" is precisely the
    # case the split exists to survive.
    #
    # Not hypothetical. On 2026-11-10 the kernel oom-killed a single Chromium
    # renderer inside an org window; systemd's default OOMPolicy=stop then tore
    # down the surface scope, and the server went with it — nine panes, four
    # mid-task agents, 90 seconds of SIGTERM and then SIGKILL. The drop-in in
    # modules/home/terminal.nix stops that particular amplification; this stops
    # every other route to the same outcome, including a compositor crash and a
    # window closed by something less polite than its close button.
    #
    # Started on demand by the wrapper above rather than wanted by a target: an
    # org's server should exist because you went to that org, not because you
    # logged in. And deliberately NOT PartOf=graphical-session.target —
    # outliving the session that started it is the entire feature.
    systemd.user.services."herdr-session@" = {
      Unit = {
        Description = "herdr session server: %i";
        Documentation = "https://herdr.dev";

        # systemd's built-in storm guard is 5 starts per 10s, which RestartSec
        # below never trips — so it is spelled out instead of inherited. Five
        # attempts, then stay down and leave one legible failure in the journal.
        StartLimitIntervalSec = "5min";
        StartLimitBurst = 5;
      };

      Service = {
        Type = "simple";
        ExecStart = "${herdrPkg}/bin/herdr --session %i server";

        # Let herdr persist session.json and hang the panes up in order, rather
        # than having systemd signal the process group from the outside. An
        # explicit `systemctl --user stop` DOES end the session and its panes —
        # that is the honest meaning of stopping this unit.
        ExecStop = "${herdrPkg}/bin/herdr --session %i server stop";

        # An agent in one pane running out of memory must not take the server,
        # and therefore every OTHER pane, down with it. Same reasoning as the
        # ghostty drop-in and the more important of the two: this process is
        # the one holding the work.
        OOMPolicy = "continue";

        # Moving the server out of the terminal's cgroup has a cost worth
        # paying attention to: the panes' memory now accumulates HERE, which
        # makes this the fattest cgroup under user.slice and therefore the
        # obvious victim for the systemd-oomd swap rule turned on in
        # modules/nixos/core.nix. Having fixed one way to lose every agent at
        # once, it would be careless to open another.
        #
        # `avoid` is a preference, not immunity — oomd still kills here if
        # there is nothing else to pick. It works by setting a user.oomd_avoid
        # xattr on the cgroup, which needs no privilege for a user unit;
        # verified present with `getfattr -d` on the live cgroup rather than
        # assumed from the manual.
        ManagedOOMPreference = "avoid";

        # This is the thing we are trying to keep alive, so bring it back when
        # it dies — but see StartLimitBurst: a server that cannot start fails
        # identically every time, and a restart loop would bury the reason.
        Restart = "on-failure";
        RestartSec = "5s";

        # User units get a minimal PATH, and herdr shells out — it detects
        # which agent a pane is running by inspecting processes, and the panes
        # themselves need a profile to start from. The panes' zsh rebuilds its
        # own PATH on top of this; this is for herdr itself.
        Environment = [
          "PATH=${config.home.profileDirectory}/bin:/run/current-system/sw/bin"
        ];
      };
    };
  };
}
