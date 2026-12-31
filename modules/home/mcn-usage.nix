# `mcn-usage`: an hourly snapshot of the Claude subscription limits (the 5-hour
# and weekly windows, in percent) of every account signed in on this machine.
# `mcn-usage show` prints the latest one per account and the weekly peaks; the
# Optimizer agent reads it for its daily report.
#
# Ported from multica-claude-node@29d2e01, home/dot_local/bin/executable_mcn-usage.tmpl
# plus home/dot_config/systemd/user/mcn-usage.{service,timer}. Neither host
# uses that repo's chezmoi setup, which only installs it on `daemon=cli` nodes.
# Changes from the source: the account list is Nix data instead of a template,
# an account with no signed-in config dir on this host is skipped instead of
# recorded as an error, and MCN_USAGE_STATE overrides the state directory.
#
# Both hosts share this module (home modules cannot branch on the host), so it
# lists both accounts and each machine records the ones it is signed in to.
#
# The script reads the account's own OAuth token for one request to an
# undocumented endpoint. It never prints or stores the token, only
# percentages and reset times; on any error it records the error name.
{ pkgs, ... }:
let
  # Same as `accounts` in multica-claude-node's home/.chezmoidata/node.yaml.
  # Dirs are relative to $HOME, tried in order; the first whose .claude.json
  # is signed in as one of the emails wins.
  accounts = {
    personal = {
      emails = [ "sebastian.stupak@pm.me" ];
      dirs = [
        ".config/claude-code/personal"
        ".claude"
      ];
    };
    datadir = {
      emails = [ "sebastian.stupak@datadir.co" ];
      dirs = [
        ".config/claude-code/datadir"
        ".claude"
      ];
    };
  };

  mcn-usage =
    pkgs.writers.writePython3Bin "mcn-usage"
      {
        # The source's style, kept so the port stays diffable against it:
        # long lines, a lambda, `l` as a name and one-line `; continue`.
        flakeIgnore = [
          "E501"
          "E702"
          "E731"
          "E741"
        ];
      }
      ''
        import datetime
        import json
        import os
        import sys
        import urllib.request

        ACCOUNTS = json.loads('${builtins.toJSON accounts}')
        STATE = os.environ.get("MCN_USAGE_STATE") or os.path.expanduser("~/.local/state/mcn-usage")
        HOME = os.path.expanduser("~")


        def config_dir(acc):
            for d in acc["dirs"]:
                p = os.path.join(HOME, d)
                try:
                    have = json.load(open(os.path.join(p, ".claude.json"))).get("oauthAccount", {}).get("emailAddress", "")
                except (OSError, ValueError):
                    continue
                if have in acc["emails"]:
                    return p
            return None


        def snapshot(name, acc):
            snap = {"at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"), "account": name}
            d = config_dir(acc)
            if not d:
                return {**snap, "error": "no config dir signed in as " + " / ".join(acc["emails"])}
            try:
                tok = json.load(open(os.path.join(d, ".credentials.json")))["claudeAiOauth"]["accessToken"]
                req = urllib.request.Request("https://api.anthropic.com/api/oauth/usage", headers={
                    "Authorization": "Bearer " + tok, "anthropic-beta": "oauth-2025-04-20", "User-Agent": "mcn-usage"})
                u = json.load(urllib.request.urlopen(req, timeout=20))
            except Exception as e:  # noqa: BLE001 - best effort
                return {**snap, "error": type(e).__name__}
            win = lambda k: {x: (u.get(k) or {}).get(x) for x in ("utilization", "resets_at")} if u.get(k) else None
            return {**snap, "five_hour": win("five_hour"), "seven_day": win("seven_day"),
                    "limits": [{k: l.get(k) for k in ("kind", "percent_precise", "resets_at", "severity", "scope_key")} for l in (u.get("limits") or [])]}


        def record():
            os.makedirs(STATE, exist_ok=True)
            for name, acc in ACCOUNTS.items():
                if not config_dir(acc):
                    continue  # not signed in on this host: no row, not an error
                s = snapshot(name, acc)
                with open(os.path.join(STATE, f"{name}.jsonl"), "a") as f:
                    f.write(json.dumps(s) + "\n")
                print(name, (s.get("seven_day") or {}).get("utilization"), s.get("error", ""))


        def show():
            for name, acc in ACCOUNTS.items():
                if not config_dir(acc):
                    continue
                try:
                    rows = [json.loads(l) for l in open(os.path.join(STATE, f"{name}.jsonl"))]
                except OSError:
                    print(name, "no history yet"); continue
                last = rows[-1]
                weeks = {}
                for r in rows:
                    w = (r.get("seven_day") or {}).get("utilization")
                    if w is None:
                        continue
                    key = datetime.date.fromisoformat(r["at"][:10]).isocalendar()
                    k = f"{key[0]}-W{key[1]:02d}"
                    weeks[k] = max(weeks.get(k, 0), w)
                print(f"{name}: now 5h={(last.get('five_hour') or {}).get('utilization')}% week={(last.get('seven_day') or {}).get('utilization')}%"
                      f" (resets {(last.get('seven_day') or {}).get('resets_at')}) {last.get('error', ''')}")
                print("  weekly peak by week:", ", ".join(f"{k} {v:.0f}%" for k, v in sorted(weeks.items())[-8:]))


        if __name__ == "__main__":
            {"record": record, "show": show}.get((sys.argv[1:] or ["show"])[0], show)()
      '';
in
{
  home.packages = [ mcn-usage ];

  systemd.user.services.mcn-usage = {
    Unit.Description = "Record Claude subscription usage (mcn-usage)";
    Service = {
      Type = "oneshot";
      # A store path, so no login shell is needed to find it.
      ExecStart = "${mcn-usage}/bin/mcn-usage record";
    };
  };

  systemd.user.timers.mcn-usage = {
    Unit.Description = "Hourly Claude subscription usage snapshot (mcn-usage)";
    Timer = {
      OnBootSec = "5min";
      OnUnitActiveSec = "1h";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
