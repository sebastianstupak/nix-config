# The Nettify Multica daemon, for the `agent-nettify` sandbox only
# (my.sandboxes.users.agent-nettify.homeModules in hosts/zagreus/default.nix).
#
# WHY HERE AND NOT multica-claude-node. That repo's rule is "never Nettify":
# it has no Nettify daemon, its nixos/apply.sh forces MCN_NETTIFY=false and
# mcn-daemon accepts only datadir's Multica login. So this unit is declared in
# nix-config, as one user unit of the sandbox, the same daemon the person's
# hand-written ~/.config/systemd/user/multica-daemon-nettify.service ran.
#
# WHAT THE SANDBOX HOLDS, all made by the person at the cutover
# (docs/AGENT-USER.md "Nettify"), never by an agent and never in nix:
# - its own Claude login (store ~/.config/claude-code/nettify) and its
#   `claude setup-token`, encrypted with systemd-creds under this user;
# - the Multica profile `nettify` (~/.multica/profiles/nettify);
# - a GitHub fine-grained token limited to the Nettify organisation (code,
#   pull requests, issues), encrypted the same way;
# - Linear, authorised once with `/mcp` in the Claude store;
# - its own copy of the nettify-rules checkout in ~/dev/nettify, whose
#   bootstrap.sh installs the account-lock and Linear-gate hooks.
# No Teleport and no Azure login (decision 2027-01-01, DATA-900).
#
# SAFE ON EVERY SWITCH. Without its Multica profile or its Claude token the
# unit's conditions fail: it stays stopped, no restart loop, the switch
# succeeds. `X-SwitchMethod = keep-old`: a switch never restarts a running
# daemon (that would kill its run); a changed unit takes effect at its next
# restart.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  home = config.home.homeDirectory;
  claudeDir = "${home}/.config/claude-code/nettify";
  credDir = "${home}/.config/credstore.encrypted";
  workspaces = "${home}/dev/nettify/.multica-runs";
  # The daemon id the Nettify runtime is bound to in Multica. Reused, so the
  # Nettify agents stay on the same runtime after the move.
  daemonId = "63ae1e5b-005c-4b88-973f-15e2c4d6b0b2";
  creds = [
    "nettify-claude-oauth"
    "nettify-github-token"
  ];

  multica = pkgs.callPackage ../../pkgs/multica-cli.nix { };

  start = pkgs.writeShellScript "multica-daemon-nettify" ''
    set -eu
    # The Nettify Claude store; the nettify-rules account lock checks it.
    export CLAUDE_CONFIG_DIR=${lib.escapeShellArg claudeDir}
    export MULTICA_CLAUDE_PATH=${lib.escapeShellArg (lib.getExe' config.my.claude.package "claude")}
    c=''${CREDENTIALS_DIRECTORY:-}
    if [ -n "$c" ] && [ -r "$c/nettify-claude-oauth" ]; then
      CLAUDE_CODE_OAUTH_TOKEN=$(cat "$c/nettify-claude-oauth")
      export CLAUDE_CODE_OAUTH_TOKEN
    fi
    if [ -n "$c" ] && [ -r "$c/nettify-github-token" ]; then
      GH_TOKEN=$(cat "$c/nettify-github-token")
      export GH_TOKEN
    fi
    mkdir -p ${lib.escapeShellArg workspaces}
    exec ${lib.getExe' multica "multica"} daemon start --foreground \
      --profile nettify \
      --daemon-id ${daemonId} \
      --device-name zagreus-nettify \
      --runtime-name "Claude (zagreus nettify)" \
      --workspaces-root ${lib.escapeShellArg workspaces} \
      --max-concurrent-tasks 1 \
      --no-auto-update
  '';

  # Stores one of `creds` encrypted under THIS user (systemd-creds --user binds
  # it to uid, name and machine, so a copy from the person cannot be used).
  # Input hidden, never on a command line, never in plain text on disk.
  storeCred = pkgs.writeShellApplication {
    name = "nettify-store-credential";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      name=''${1:-}
      case "$name" in
        ${lib.concatStringsSep " | " creds}) ;;
        *)
          echo "usage: nettify-store-credential ${lib.concatStringsSep "|" creds}" >&2
          exit 2
          ;;
      esac
      d=${lib.escapeShellArg credDir}
      mkdir -p "$d"
      chmod 700 "$d"
      read -rsp "Paste $name (input hidden), then Enter: " value
      echo
      if [ -z "$value" ]; then
        echo "empty, nothing saved" >&2
        exit 1
      fi
      umask 077
      printf %s "$value" | systemd-creds --user encrypt --name="$name" - "$d/$name.new"
      unset value
      mv -f "$d/$name.new" "$d/$name"
      echo "saved (encrypted): $d/$name"
    '';
  };

  # AC 5 of DATA-900: run as agent-nettify before the daemon starts. Fails
  # unless the nettify-rules guards are installed in THIS user's Claude store,
  # point into its own home, and the account lock really denies a wrong login.
  cutoverCheck = pkgs.writeShellApplication {
    name = "nettify-cutover-check";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.gnugrep
      pkgs.bash
    ];
    text = ''
      me=${lib.escapeShellArg config.home.username}
      home=${lib.escapeShellArg home}
      cfg=${lib.escapeShellArg claudeDir}
      creddir=${lib.escapeShellArg credDir}
      rules="$home/dev/nettify"
      acct="$rules/.claude/hooks/assert-account.sh"
      lin="$rules/.claude/hooks/linear-review.sh"
      fails=0
      pass() { echo "PASS  $1"; }
      fail() { echo "FAIL  $1"; fails=$((fails + 1)); }

      if [ "$(id -un)" != "$me" ]; then
        echo "run this as $me (sudo -iu $me nettify-cutover-check)" >&2
        exit 2
      fi

      # The rules checkout: own files, nobody else may change the hooks.
      for f in "$acct" "$lin" "$rules/tools/nettify-profile.sh"; do
        if [ -f "$f" ] && [ "$(stat -c %U "$f")" = "$me" ] && [ -z "$(find "$f" -perm /022)" ]; then
          pass "$f is $me's and not writable by others"
        else
          fail "$f missing, not $me's, or group/world writable"
        fi
      done

      for d in "$cfg" "$creddir"; do
        if [ "$(stat -c '%U %a' "$d" 2>/dev/null)" = "$me 700" ]; then pass "$d is 700"; else fail "$d is not a 700 directory of $me"; fi
      done

      # The hooks in the Claude store's settings.json, exactly as bootstrap.sh
      # writes them, and no hook command pointing under another home.
      s="$cfg/settings.json"
      cmds() { jq -r --arg ev "$1" '.hooks[$ev] // [] | .[] | .hooks[]? | .command // empty' "$s" 2>/dev/null; }
      want_start="bash \"$acct\" SessionStart"
      want_pre="bash \"$acct\" PreToolUse"
      want_lin="bash \"$lin\""
      if cmds SessionStart | grep -qxF "$want_start"; then pass "SessionStart: account lock"; else fail "SessionStart account lock missing in $s"; fi
      if cmds PreToolUse | grep -qxF "$want_pre"; then pass "PreToolUse: account lock"; else fail "PreToolUse account lock missing in $s"; fi
      gate=$(jq -r '.hooks.PreToolUse // [] | .[] | select(.matcher == "^mcp__(plugin_linear_)?linear__") | .hooks[]? | .command // empty' "$s" 2>/dev/null || true)
      if printf '%s\n' "$gate" | grep -qxF "$want_lin"; then pass "PreToolUse: Linear write gate"; else fail "Linear write gate missing in $s"; fi
      foreign=$(jq -r '.hooks // {} | .[] | .[] | .hooks[]? | .command // empty' "$s" 2>/dev/null | grep -oE '/home/[^/" ]+' | grep -vxF "$home" || true)
      if [ -z "$foreign" ]; then pass "no hook points outside $home"; else fail "hooks point into another home: $foreign"; fi

      # The lock denies a wrong login (a throwaway store, signed in as nobody
      # allowed), and denies a session with no Claude store selected at all.
      t=$(mktemp -d)
      trap 'rm -rf "$t"' EXIT
      echo '{}' >"$t/.credentials.json"
      echo '{"oauthAccount":{"emailAddress":"wrong-account@example.invalid"}}' >"$t/.claude.json"
      out=$(NETTIFY_CLAUDE_CONFIG_DIR="$t" CLAUDE_CONFIG_DIR="$t" bash "$acct" PreToolUse </dev/null || true)
      if grep -q '"permissionDecision":"deny"' <<<"$out" && grep -q 'wrong-account@example.invalid' <<<"$out"; then
        pass "account lock denies a wrong login"
      else
        fail "account lock did not deny a wrong login: $out"
      fi
      out=$(env -u CLAUDE_CONFIG_DIR bash "$acct" PreToolUse </dev/null || true)
      if grep -q '"permissionDecision":"deny"' <<<"$out"; then pass "account lock denies no store"; else fail "account lock allowed a session with no store: $out"; fi

      # The real store: signed in as an allowed account.
      out=$(CLAUDE_CONFIG_DIR="$cfg" bash "$acct" SessionStart </dev/null || true)
      if grep -q 'nettify account active' <<<"$out"; then pass "real store signed in as an allowed account"; else fail "real store not signed in as an allowed account: $out"; fi

      # The logins the daemon needs (present, never read).
      for c in ${lib.escapeShellArgs creds}; do
        if [ -s "$creddir/$c" ]; then pass "credential $c stored"; else fail "credential $c missing (nettify-store-credential $c)"; fi
      done
      if [ -s "$home/.multica/profiles/nettify/config.json" ]; then pass "Multica profile nettify"; else fail "Multica profile nettify missing"; fi

      if [ "$fails" -gt 0 ]; then
        echo "$fails check(s) FAILED: do not start the daemon"
        exit 1
      fi
      echo "all checks passed"
    '';
  };
in
{
  home.packages = [
    pkgs.gh
    pkgs.jq
    storeCred
    cutoverCheck
  ];

  # git over https to GitHub uses the Nettify-only token (GH_TOKEN, set by the
  # daemon from its credential) through gh. No ssh key exists here.
  programs.git.settings.credential."https://github.com".helper = [
    ""
    "!${lib.getExe pkgs.gh} auth git-credential"
  ];

  # Linear in the Nettify Claude store only; `/mcp` there authorises it once.
  # Merged, never replaced: .claude.json also holds the login.
  home.activation.nettifyClaudeStore = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    mkdir -p ${lib.escapeShellArg claudeDir}
    chmod 700 ${lib.escapeShellArg claudeDir}
    state=${lib.escapeShellArg "${claudeDir}/.claude.json"}
    [ -s "$state" ] || echo '{}' > "$state"
    tmp="$(mktemp)"
    if ${lib.getExe pkgs.jq} '.mcpServers = ((.mcpServers // {}) + {linear: {type: "http", url: "https://mcp.linear.app/mcp"}})' \
         "$state" > "$tmp" 2>/dev/null; then
      if ! ${pkgs.diffutils}/bin/cmp -s "$state" "$tmp"; then
        mv "$tmp" "$state"
      else
        rm -f "$tmp"
      fi
    else
      rm -f "$tmp"
      echo "nettify: $state is not valid JSON; Linear left unset" >&2
    fi
  '';

  systemd.user.services.multica-daemon-nettify = {
    Unit = {
      Description = "Multica agent daemon for Nettify (agent-nettify sandbox)";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
      # Not logged in yet = stay stopped, quietly (no failure, no restart loop).
      ConditionPathExists = [
        "%h/.multica/profiles/nettify/config.json"
        "%h/.config/credstore.encrypted/nettify-claude-oauth"
      ];
      # A switch never restarts a running daemon: that would kill its run.
      X-SwitchMethod = "keep-old";
    };
    Service = {
      Type = "simple";
      ImportCredential = creds;
      Environment = [ "MULTICA_DAEMON_ID=${daemonId}" ];
      ExecStart = "${pkgs.bash}/bin/bash -l ${start}";
      Restart = "on-failure";
      RestartSec = 10;
      Nice = 10;
      CPUWeight = 50;
      IOWeight = 50;
      MemoryHigh = "4G";
    };
    Install.WantedBy = [ "default.target" ];
  };
}
