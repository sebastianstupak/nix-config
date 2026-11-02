# Claude Code settings this machine owns: notification channel, plus a hook that
# rings the terminal bell.
#
# Settings are jq-MERGED, never written wholesale. Claude Code writes to
# ~/.claude/settings.json itself (theme, the "you accepted this dialog" flags),
# so an xdg.configFile would put a read-only store symlink where the app expects
# a writable file and every in-app settings change would fail. Merging leaves
# everything else — including keys added by future versions — untouched.
#
# The reason two mechanisms are needed at all: a desktop notification and the
# waybar workspace badge travel different transports, and no single channel
# feeds both. All three were measured on this machine:
#
#   auto (the default)  posts straight to D-Bus. swaync shows it, the terminal
#                       learns nothing, so no badge.
#   terminal_bell       writes BEL, so the badge fires — but it REPLACES the
#                       desktop notification rather than adding to it. The D-Bus
#                       Notify vanished entirely, taking the swaync popup and
#                       its entry in the notification centre with it.
#   ghostty             routes through the terminal, which raises the
#                       notification itself (the D-Bus sender becomes ghostty,
#                       not Claude Code). Keeps the notification, but raising a
#                       notification is not ringing a bell, so no badge.
#
# So: `ghostty` for the notification, and the hook below for the bell. The hook
# is the part that will need re-checking if Claude Code changes how hooks are
# spawned — the setting alone cannot do both.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # `ghostty`, not `terminal_bell`. Measured: terminal_bell does fire the badge,
  # but it REPLACES the desktop notification rather than adding to it — the
  # D-Bus Notify disappeared entirely, taking the swaync popup and its entry in
  # the notification centre with it. `ghostty` keeps the notification (raised by
  # the terminal, so it is attributed to ghostty), and the hook below supplies
  # the bell that terminal_bell would have given.
  notifChannel = "ghostty";

  # The bell the `ghostty` channel does not ring.
  #
  # Writing to /dev/tty is not an option: hooks are spawned without a
  # controlling terminal, so that open fails. Walk up instead — the hook's
  # ancestry runs through the Claude Code process, which does own the pty
  # (`.claude-wrapped` on /dev/pts/N), so the first ancestor with a tty is this
  # session's terminal. That makes the bell land on the right window even with
  # several sessions open, without the hook needing to know which it is.
  bellScript = pkgs.writeShellApplication {
    name = "claude-notify-bell";
    runtimeInputs = [
      pkgs.procps
      pkgs.coreutils
    ];
    text = ''
      # Hooks receive JSON on stdin; drain it so Claude Code never blocks on a
      # full pipe, and ignore it — the bell is the same for every notification.
      cat >/dev/null 2>&1 || true

      pid=$PPID
      # 12 is generous: the observed chain is hook -> shell -> claude, and a
      # bounded loop cannot spin if the tree is ever unexpected.
      for _ in $(seq 1 12); do
        [ -z "$pid" ] && break
        [ "$pid" = "1" ] && break
        tty=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ')
        case "$tty" in
          pts/*)
            printf '\a' > "/dev/$tty" 2>/dev/null || true
            exit 0
            ;;
        esac
        pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
      done
      # No pty found (a headless or piped session) — a missing bell is not worth
      # failing a hook over.
      exit 0
    '';
  };
  # ~/.claude.json, the default config dir's state file. NOT
  # ~/.claude/settings.json and not inside ~/.claude at all: with
  # $CLAUDE_CONFIG_DIR unset, Claude Code keeps MCP servers and per-project
  # state in this one file beside the directory.
  defaultState = "${config.home.homeDirectory}/.claude.json";
in
{
  options.my.claude.mcpServers = lib.mkOption {
    type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
    default = { };
    example = lib.literalExpression ''
      { blender = { type = "stdio"; command = "/nix/store/.../bin/mcp-for-blender"; }; }
    '';
    description = ''
      MCP servers available to the DEFAULT Claude Code config dir — every
      directory on this machine that is not inside a profile tree. The
      per-profile equivalent is `my.claude.profiles.<name>.mcpServers`
      (modules/home/claude-code-profiles.nix); this is the one a module can set
      when the server belongs to the machine rather than to one org, as
      modules/home/blender.nix does.

      Merged into ~/.claude.json rather than written there, for the same reason
      the profile version is: a server added by hand with `claude mcp add` must
      survive activation. The flip side is that removing an entry here does not
      remove it from the machine — run `claude mcp remove <name>` for that.
    '';
  };

  config.home.activation = {
    # Applied to EVERY config dir, not just ~/.claude: a per-directory profile
    # (modules/home/claude-code-profiles.nix) is a separate config dir with its own
    # settings.json, so a work session would otherwise run without the notification
    # channel or the bell — the one place where missing a notification costs most.
    claudeCodeSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      for settings in ${
        lib.escapeShellArgs (map (dir: "${dir}/settings.json") config.my.claude.configDirs)
      }; do
      mkdir -p "$(dirname "$settings")"
      [ -s "$settings" ] || echo '{}' > "$settings"

      tmp="$(mktemp)"
      # The Notification array is rebuilt rather than appended to: entries whose
      # command mentions this script are dropped first, so re-running (or a
      # rebuild that changes the store path) replaces our entry instead of
      # stacking a second copy — while any hook the user added themselves is
      # carried through untouched.
      if ${pkgs.jq}/bin/jq \
           --arg c ${lib.escapeShellArg notifChannel} \
           --arg cmd ${lib.escapeShellArg "${bellScript}/bin/claude-notify-bell"} \
           '.preferredNotifChannel = $c
            | .hooks.Notification =
                (((.hooks.Notification // [])
                  | map(select(
                      ([.hooks[]?.command // ""] | any(test("claude-notify-bell"))) | not
                    )))
                 + [{ hooks: [ { type: "command", command: $cmd } ] }])' \
           "$settings" > "$tmp" 2>/dev/null; then
        # Only replace on a successful parse+write. A half-written settings.json
        # would silently disable every setting in it, which is worse than not
        # applying this one.
        if ! ${pkgs.diffutils}/bin/cmp -s "$settings" "$tmp"; then
          mv "$tmp" "$settings"
          echo "claude-code: notif channel ${notifChannel} + bell hook applied to $settings"
        else
          rm -f "$tmp"
        fi
      else
        rm -f "$tmp"
        echo "claude-code: $settings is not valid JSON; left untouched" >&2
      fi
      done
    '';

    # Same merge-not-replace shape as the per-profile one, against the default
    # config dir's state file. Kept as its own activation entry so a malformed
    # ~/.claude.json cannot cost the notification channel as well.
    claudeCodeMcpServers = lib.mkIf (config.my.claude.mcpServers != { }) (
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        state=${lib.escapeShellArg defaultState}
        [ -s "$state" ] || echo '{}' > "$state"

        tmp="$(mktemp)"
        if ${pkgs.jq}/bin/jq \
             --argjson servers ${lib.escapeShellArg (builtins.toJSON config.my.claude.mcpServers)} \
             '.mcpServers = ((.mcpServers // {}) + $servers)' \
             "$state" > "$tmp" 2>/dev/null; then
          # Replace only on a clean parse+write: this file also holds the
          # credentials pointer and every per-project setting, so a truncated
          # one costs a re-login and the whole project history.
          if ! ${pkgs.diffutils}/bin/cmp -s "$state" "$tmp"; then
            mv "$tmp" "$state"
            echo "claude-code: user mcp servers applied (${lib.concatStringsSep ", " (lib.attrNames config.my.claude.mcpServers)})"
          else
            rm -f "$tmp"
          fi
        else
          rm -f "$tmp"
          echo "claude-code: $state is not valid JSON; mcp servers left unset" >&2
        fi
      ''
    );
  };
}
