# Terminal: Ghostty (GPU-accelerated, native Wayland, great Nix module) + zellij
# as the multiplexer. Install ghostty from nixpkgs (not the upstream flake) to
# avoid Wayland/OpenGL ABI issues; the system enables hardware.graphics so the
# desktop-launch GL path works.
{ ... }:
{
  programs.ghostty = {
    enable = true;
    enableZshIntegration = true;
    installVimSyntax = true;
    settings = {
      font-family = "JetBrainsMono Nerd Font";
      font-size = 12;
      background-opacity = 0.95;
      # colors/fonts are driven by the Stylix theming layer.

      # Always open in $HOME. Ghostty 1.2+ runs as a single-instance systemd
      # user service, so new windows are spawned by a long-lived daemon and
      # `window-inherit-working-directory` (default true) wins over
      # `working-directory` — inheriting whatever the last focused surface had
      # (typically ~/nix-config). Both must be set. Trade-off: new tabs/splits
      # no longer inherit the current directory either; there is no upstream
      # knob to separate the two (ghostty-org/ghostty#9438).
      working-directory = "home";
      window-inherit-working-directory = false;

      # How a bell is shown. Default is `no-system,no-audio,attention,title,
      # no-border`; this trades `title` for `border`.
      #
      # `title` prepends a literal bell emoji (U+1F514) to the window title, which sits
      # badly next to Claude Code's own title text and was the one place a colour-emoji
      # font shows up in an otherwise monochrome, Kanagawa-themed desktop.
      # `border` signals the same thing by outlining the alerted surface until
      # it is refocused — same information, no glyph, and it marks WHICH split
      # rang rather than just which window.
      #
      # `attention` is deliberately kept: it is what raises the window's urgency
      # hint, which Hyprland turns into the workspace badge that waybar renders.
      # Dropping it would silently remove that badge — see the transport notes in
      # modules/home/claude-code.nix, where the bell exists to feed exactly that.
      bell-features = "no-system,no-audio,attention,no-title,border";

      # Show the window title in ghostty itself rather than in waybar (which
      # deliberately has no `hyprland/window` module — see waybar.nix).
      #
      # `client` rather than the default `auto`: on Wayland, `auto` prefers
      # SERVER-side decorations wherever the compositor speaks
      # org_kde_kwin_server_decoration, and Hyprland does — but Hyprland's
      # server-side decoration is just a border, it draws no title text. So the
      # title had nowhere to appear. Forcing CSD makes GTK draw a real header bar.
      #
      # With enableZshIntegration above, ghostty tracks the running command, so
      # the header reads `claude`/`nvim`/... per window instead of a static name.
      window-decoration = "client";
      # Second line under the title: which directory this surface is in.
      window-subtitle = "working-directory";
    };
  };

  # One process running out of memory must not take the whole window with it.
  #
  # Ghostty 1.2+ puts every surface in its own transient systemd scope
  # (`app-ghostty-surface-transient-<pid>.scope`), and systemd's
  # DefaultOOMPolicy is `stop`: when the KERNEL oom-killer kills ANY single
  # process in a scope, systemd then tears down the ENTIRE scope. The kernel's
  # choice is usually a deliberately sacrificial one — Chromium nices its
  # renderers to oom_score_adj=300 precisely so they die first — so the policy
  # turns a survivable event into a catastrophic one.
  #
  # On 2026-11-10 that cost an org window: one oom-killed Chromium renderer
  # under a Playwright run, and systemd stopped the surface scope holding nine
  # herdr panes and four mid-task agents. `OOMPolicy=continue` leaves the
  # kernel's kill as the only casualty. modules/home/herdr.nix fixes the other
  # half of that incident — the server should not have been in here at all.
  #
  # MemoryHigh is the companion guardrail: not a kill, a throttle. Above it the
  # kernel reclaims this scope's pages aggressively instead of letting one
  # window starve the machine (the scope above peaked at 10.8G of 16G RAM, plus
  # 5.2G of swap, having been alive four days). Raise it if a legitimately
  # heavy window crawls — it is a soft limit, so nothing fails, it only slows.
  #
  # The filename matters: systemd reads drop-ins from every dash-truncated
  # prefix of a unit name, so `app-ghostty-.scope.d` reaches every surface
  # scope without naming the pid that only exists at runtime. Verified with
  # `systemctl --user show <scope> -p OOMPolicy`.
  xdg.configFile."systemd/user/app-ghostty-.scope.d/oom-policy.conf".text = ''
    [Scope]
    OOMPolicy=continue
    MemoryHigh=8G
  '';

  # Terminal multiplexer. Shell integration is intentionally OFF — enabling it
  # auto-starts zellij on every interactive shell; launch it deliberately instead.
  programs.zellij = {
    enable = true;
    enableZshIntegration = false;
    settings = {
      pane_frames = false;
    };
  };
}
