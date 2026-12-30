# The nettify account (modules/nixos/nettify-user.nix): the tools the tree
# needs and its three long-running services. Deliberately NOT importing
# ../../modules/home — that is the personal desktop, its secrets and its
# identities, which this account must not have.
{ config, pkgs, ... }:
let
  home = config.home.homeDirectory;
  tree = "${home}/dev/nettify";

  # One Claude store for the whole account. The personal account needs the
  # per-directory wrapper (modules/home/claude-code-profiles.nix) because it
  # holds several subscriptions; this one holds exactly one.
  claudeConfigDir = "${home}/.config/claude-code/nettify";

  # Units get no login shell, so PATH is spelled out: Nix packages first, then
  # the native installs (claude, multica) in ~/.local/bin — the same order the
  # hand-written units had.
  unitPath = "/etc/profiles/per-user/nettify/bin:/run/current-system/sw/bin:${home}/.local/bin";

  dotnetSdks = pkgs.dotnetCorePackages.combinePackages [
    pkgs.dotnet-sdk_10
    pkgs.dotnet-sdk_8
  ];

  approver = {
    org = "Nettify";
    authors = "peter-jurnecka";
    interval = "10";
  };
in
{
  home = {
    username = "nettify";
    homeDirectory = "/home/nettify";
    stateVersion = "26.05";

    sessionVariables.CLAUDE_CONFIG_DIR = claudeConfigDir;
    sessionPath = [ "${home}/.local/bin" ];

    packages = with pkgs; [
      claude-code
      gh
      jq
      curl
      ripgrep
      gnumake
      unzip
      python3
      nodejs
      pnpm
      go
      dotnetSdks
      azure-cli
      opentofu
    ];
  };

  programs = {
    home-manager.enable = true;
    zsh.enable = true; # the login shell; sources the session variables above
    direnv = {
      enable = true;
      nix-direnv.enable = true;
    };

    # Same author the personal account uses for nettify (my.orgs.nettify).
    # Unsigned: the signing key lives in the personal account and is not
    # copied here. To sign, give this account its own SSH key and register it
    # on GitHub as a signing key — see docs/NETTIFY-USER.md.
    git = {
      enable = true;
      settings.user = {
        name = "sebastianstupak";
        email = "sebastian.stupak@pm.me";
      };
    };
  };

  # The three services the personal account used to run from hand-written
  # units. Each is SKIPPED (not failed) until its files exist, so the first
  # switch is harmless before the data has moved; start them by hand after.
  systemd.user.services = {
    multica-daemon-nettify = {
      Unit = {
        Description = "Multica agent daemon for Nettify only (Multica user nettify-runner)";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
        ConditionPathExists = [
          "${home}/.local/bin/multica"
          "${home}/.multica/profiles/nettify/config.json"
        ];
      };
      Service = {
        Type = "simple";
        Environment = [
          "MULTICA_DAEMON_ID=63ae1e5b-005c-4b88-973f-15e2c4d6b0b2"
          "CLAUDE_CONFIG_DIR=${claudeConfigDir}"
          "PATH=${unitPath}"
        ];
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${tree}/.multica-runs";
        # Flags copied from the old unit. Its own profile and daemon id, so it
        # never shares ~/.multica/daemon.id with another daemon.
        ExecStart = "${home}/.local/bin/multica daemon start --foreground --profile nettify --daemon-id 63ae1e5b-005c-4b88-973f-15e2c4d6b0b2 --device-name zagreus-nettify --runtime-name \"Claude (zagreus nettify)\" --workspaces-root ${tree}/.multica-runs --max-concurrent-tasks 1 --no-auto-update";
        Restart = "on-failure";
        RestartSec = 10;
        Nice = 10;
        CPUWeight = 50;
        IOWeight = 50;
        MemoryHigh = "4G";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # Claude Code Remote Control server: new nettify sessions can be started
    # from claude.ai/code or the phone. tools/remote-control.sh in the tree
    # carries the reasoning (permission mode, spawn mode).
    claude-rc-nettify = {
      Unit = {
        Description = "Claude Code Remote Control server for the nettify working folder";
        Documentation = [ "https://code.claude.com/docs/en/remote-control" ];
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
        ConditionPathExists = "${tree}/tools/remote-control.sh";
        # A refused login would otherwise retry every 10s forever.
        StartLimitIntervalSec = 300;
        StartLimitBurst = 5;
      };
      Service = {
        Type = "simple";
        WorkingDirectory = tree;
        Environment = [
          "CLAUDE_CONFIG_DIR=${claudeConfigDir}"
          "PATH=${unitPath}"
          "TERM=dumb" # it draws a TUI; keeps escape codes out of the journal
        ];
        ExecStart = "${pkgs.bash}/bin/bash ${tree}/tools/remote-control.sh serve";
        Restart = "always";
        RestartSec = 10;
        StandardInput = "null";
        SyslogIdentifier = "claude-rc-nettify";
        TimeoutStopSec = 20;
        KillMode = "mixed";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # Approves Nettify PRs from the listed authors. Approves as whichever
    # GitHub account `gh` is logged in as in THIS account.
    nettify-auto-approver = {
      Unit = {
        Description = "Auto-approve Nettify PRs awaiting review from configured authors";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
        ConditionPathExists = "${tree}/auto-approver/approve-nettify-prs.sh";
        # If gh loses its credentials the script exits 1.
        StartLimitIntervalSec = 600;
        StartLimitBurst = 5;
      };
      Service = {
        Type = "simple";
        WorkingDirectory = "${tree}/auto-approver";
        Environment = [ "PATH=${unitPath}" ];
        ExecStart = "${pkgs.bash}/bin/bash ${tree}/auto-approver/approve-nettify-prs.sh --org ${approver.org} --authors ${approver.authors} --interval ${approver.interval}";
        Restart = "always";
        RestartSec = 30;
        StandardInput = "null";
        SyslogIdentifier = "nettify-auto-approver";
        # A few MB of bash; keep oomd from ever picking it.
        ManagedOOMPreference = "avoid";
        TimeoutStopSec = 30; # the script traps TERM and logs "Stopped."
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
