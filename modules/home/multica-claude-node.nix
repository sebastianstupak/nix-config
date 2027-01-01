# multica-claude-node: the Multica agent node setup, owned by its own repo.
#
# nix installs the packages (chezmoi, claude-code, and the multica CLI stays
# wherever it already is); datadir/multica-claude-node owns the config. It is a
# flake input (`flake = false`, see flake.nix), and on every activation its
# nixos/apply.sh runs from that read-only store path. That renders the
# chezmoi config with fixed answers (no binary installs, CLI daemons, no
# Nettify) and runs `chezmoi apply`: no prompts, no network. The exact
# invocation is that repo's README section "nix-config (NixOS)".
#
# What it puts in $HOME: ~/.local/bin/mcn-daemon, mcn-doctor and mcn-usage,
# the user units mcn-daemon@.service, mcn-daemon-watchdog@.{service,timer} and
# mcn-usage.{service,timer}, and its pinned keys in ~/.claude/settings.json
# (attribution.*, env.DISABLE_AUTOUPDATER) and ~/.multica/config.json
# (server_url, app_url, max_concurrent_tasks). None of those keys is set here
# or in claude-code*.nix: one owner per key.
#
# SAFE ON EVERY SWITCH. A running daemon is never restarted by an apply; a
# changed unit takes effect at that daemon's next restart. A daemon that is not
# logged in yet is left stopped with a note in the activation log. Without a
# user systemd session it only writes the units. The one-time login per daemon
# (a Multica token of ops@datadir.co, never in nix) is in the README. A failed
# apply is reported and does not fail the rest of the home-manager activation.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.multicaClaudeNode;
in
{
  options.my.multicaClaudeNode.daemons = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    example = [
      "main-personal"
      "chat-personal"
    ];
    description = ''
      Standalone Multica daemons this host runs, as `mcn-daemon@<name>` user
      units: names from multica-claude-node's home/.chezmoidata/node.yaml
      `daemonDefs`. Set per host (hosts/<host>/default.nix), because a home
      module cannot tell which machine it is evaluated for. Empty = nothing
      from multica-claude-node is applied on this host.
    '';
  };

  config = lib.mkIf (cfg.daemons != [ ]) {
    # For plain `chezmoi diff` / `chezmoi verify` on the node: apply.sh writes
    # the store path as sourceDir into ~/.config/chezmoi/chezmoi.toml.
    home.packages = [ pkgs.chezmoi ];

    # After linkGeneration AND reloadSystemd. mcn-usage.{service,timer} used to
    # be home-manager symlinks (the old modules/home/mcn-usage.nix):
    # - after linkGeneration, the old links are gone, so chezmoi writes its own
    #   files in their place instead of racing the cleanup;
    # - after reloadSystemd, sd-switch has already stopped the units the old
    #   generation had and the new one lacks. Run before it, chezmoi's
    #   `enable --now mcn-usage.timer` is undone by that stop, and the script is
    #   run_onchange, so no later switch would start the timer again.
    home.activation.multicaClaudeNode =
      lib.hm.dag.entryAfter
        [
          "linkGeneration"
          "reloadSystemd"
        ]
        ''
          # `run` skips it in a home-manager dry run.
          run ${pkgs.coreutils}/bin/env \
            PATH="${
              lib.makeBinPath [
                pkgs.bash
                pkgs.coreutils
                pkgs.gnugrep
                pkgs.gnused
                pkgs.gawk
                pkgs.systemd
                pkgs.python3
              ]
            }:$PATH" \
            MCN_DAEMONS=${lib.escapeShellArg (lib.concatStringsSep "," cfg.daemons)} \
            MCN_CLAUDE_BIN=${lib.escapeShellArg "${config.my.claude.package}/bin/claude"} \
            MCN_CHEZMOI=${lib.escapeShellArg "${pkgs.chezmoi}/bin/chezmoi"} \
            ${pkgs.bash}/bin/bash ${inputs.multica-claude-node}/nixos/apply.sh \
            || echo "multica-claude-node: apply failed (exit $?); rest of the activation continues. Retry: chezmoi apply" >&2
        '';
  };
}
