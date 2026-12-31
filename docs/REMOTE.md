# Remote access

Reaching one of these machines from another — or from a Windows or macOS box.
Two separate things, and it is worth keeping them separate in your head:

- **A terminal.** SSH, plus `herdr` sessions that were already running. This is
  what you want for Claude Code, and it is the one that works over a phone
  tether.
- **A desktop.** Two protocols, deliberately — Sunshine where it is good,
  VNC where it is the only thing that works. See "Desktop across three
  operating systems" below for why that is not redundancy.

The mechanism and the reasoning live in `modules/nixos/remote.nix`. This file is
the walkthrough.

## How it is reachable

Netbird (`modules/nixos/netbird.nix`). Every machine gets a stable
`100.64.0.0/10` address and an overlay FQDN no matter which NAT it is behind, so
there is no port forwarding, no dynamic DNS, and no third-party rendezvous
service.

**Every port is opened on `wt0` only.** `modules/nixos/core.nix` deliberately
leaves sshd unreachable, because these are laptops that join café and hotel
networks. Nothing here changes that: the physical NICs still see a closed port.

Find a machine's address with:

```bash
netbird status          # "NetBird IP" and "FQDN"
```

### Peer names are not hostnames

The overlay FQDN is `<peer name>.netbird.cloud`, and the peer name is whatever
the machine was called **when it enrolled** — NetBird never updates it when the
hostname changes. Both NixOS machines enrolled while they still shared the name
`workstation`, so NetBird disambiguated them by appending part of the overlay
IP, giving the memorable `workstation-98-165.netbird.cloud`. Renamed in the
dashboard to `hestia` / `zagreus`; the FQDN follows immediately. Rename there,
not in this repo.

### Re-enrolling a peer drops it from its groups — and DNS rides on groups

Deleting a peer and letting it re-enrol gives it a **new overlay IP** and only
the groups its setup key auto-assigns. The FQDN survives, because that follows
the peer *name*, which comes from the hostname.

The part that bites: **NetBird distributes DNS nameservers by group, not to
everyone.** The `datadir dev` nameserver — the one that resolves
`git.datadir.dev` and friends — is distributed to `dev` and `ops`. A
re-enrolled peer landing only in `my-devices` therefore came up with
`Nameservers: 0/0 Available` and could not resolve a single `datadir.dev`
name, while SSH by overlay address kept working perfectly. It reads like a
DNS outage rather than a group-membership change.

Fixed by adding `my-devices` to that nameserver's distribution groups. Check
after any re-enrolment:

```bash
netbird status | grep -i nameserver     # want 1/1 Available, not 0/0
resolvectl query git.datadir.dev        # want an answer on link wt0
```

Worth knowing too: `dev` and `ops` look vestigial because no *policy*
references them — but they are what the DNS distribution keys on. Do not
delete them on the strength of the policy list alone.

### Why you kept having to run `netbird up`

Because the personal machines were enrolled **interactively via SSO**, and the
account has `peer_login_expiration_enabled` with a 24-hour window — so every
day the login expires and the peer demands a browser round-trip. The servers
never did this because they were enrolled with **setup keys**, which are exempt.

Fixed per-peer (`login_expiration_enabled: false`) on `my-devices` rather than
account-wide, deliberately: the account-wide default should stay ON so that a
collaborator's device still expires. Check with:

```bash
netbird status | grep -i expire   # or the Peers table in the dashboard
```

The durable alternative, if you ever want hands-off enrolment of a new machine,
is `services.netbird.clients.default.login.setupKeyFile` pointing at a sops
secret — that is how the servers were done.

### Docking drops peers onto a relay, and they can stay there

Plugging hestia into Ethernet made Moonlight fail, then work again a minute
later with nothing changed. Worth writing down because every part of it is
misleading.

**What happens.** The dock's NIC comes up on the *same subnet* as wifi and with
a lower route metric, so there are two default routes:

```
default via 192.168.1.1 dev enp0s13f0u1u1u4 src 192.168.1.128 metric 100
default via 192.168.1.1 dev wlp0s20f3       src 192.168.1.229 metric 600
```

Already-negotiated ICE paths were built on the old address, so they break.
NetBird's control plane keeps reporting `Management: Connected`,
`Signal: Connected` and the overlay IP is unchanged — only the *data* path is
dead. Peers with active traffic re-gather candidates and recover on their own
(apollo did, within a minute). **Idle peers do not**: forge sat at
`Connection type: Relayed` with `ICE candidate endpoints: -/-` for fifteen
minutes, routing through Frankfurt, and pinging it did not shake it loose.

**The fix, which needs no root:**

```bash
netbird down && netbird up
netbird status -d | grep -E "netbird.cloud:|Connection type|Latency"
```

`netbird status` already works as your user because the daemon's RPC socket is
user-accessible, so there is no reason to reach for sudo. Measured result:
forge went `Relayed` → `P2P` at 20 ms, apollo stayed `P2P` at 3.8 ms.

**The unit, if you do want systemctl, is `netbird.service`** — not
`netbird-default.service`, which does not exist and which both a web search and
an earlier guess here got wrong. `services.netbird.clients.<key>` has its own
`name` option defaulting to `"netbird"`, and the unit is derived from
`client.name`, not from the attribute key (nixpkgs
`nixos/modules/services/networking/netbird.nix`:
`default = if client.name != "netbird" then "netbird-${client.name}" else client.name`).

**Things that are NOT the cause**, each of which cost time:

- **The gateway.** All three static-port outbound NAT rules exist on OPNsense,
  scoped to `LAN net` (not to a single host IP, so a new DHCP address matches
  fine), `static-port` YES, in Hybrid mode — including zagreus's `51821`.
  Nothing to change there.
- **An endpoint that is not `:51820`.** `netbird status -d` showing
  `86.49.241.18:51648` is an ICE *server-reflexive* candidate from the agent's
  ephemeral socket, not the WireGuard listen port. `ss -ulnp | grep 51820`
  confirms WireGuard is where it should be. This is normal and is not evidence
  the static-port rule failed.
- **ICE being unable to choose between two local candidates.** forge recovered
  to `P2P` with both NICs still up, so the dual-interface setup triggers the
  churn but does not prevent a direct path.
- **Ping.** apollo shows 100% packet loss over the overlay while streaming
  happily — it is Windows, and Windows Firewall drops inbound ICMP by default.
  Never use ping as a health check against the Windows peer.

**To stop it recurring**, don't keep two default routes on one subnet: have
NetworkManager drop wifi while Ethernet is up. **Now implemented** in
`modules/nixos/laptop.nix`, so the `netbird down && netbird up` above is a
recovery command rather than the standing answer.

That took much longer than it should have, because this section treats the
symptom as "already-negotiated ICE paths break on an address change" — true,
self-healing, and therefore easy to file as a curiosity. It is not the whole
story. Two addresses on one subnet break ICE **continuously**, not just at the
moment the second one appears, and that is what was killing Moonlight for
days. See "Moonlight drops: two addresses on one subnet made ICE run on
guesses" below for the mechanism and the three commands that show it.

## The firewall trusts the whole overlay — Netbird's policy is the real control

**Read this before adding peers.** `my.remote` opens port 22 on `wt0`, and that
rule does not distinguish between peers: *every* machine on the Netbird network
can reach SSH and Sunshine's control ports. At the time of writing this network
had **seven** peers, not two.

That is a deliberate split of responsibilities, not an oversight. The firewall
answers "which interface", and Netbird answers "which peer" — because peers are
identified by enrolled identity, which is exactly what an access policy should
key on. The thing to **not** do is pin the firewall to peer IPs: Netbird hands
those out from its management plane and a re-enrolled peer gets a new one, so
the rule would silently either stop matching (locking you out) or keep matching
an address that now belongs to something else.

So set the policy in the NetBird dashboard: replace the default
all-peers-to-all-peers rule with one that allows only your own machines, and
narrow it to the ports below rather than "all". Group your machines and write
the policy against the group, so adding a fourth is one membership change.

Policies are **port-scoped and one-way**, which is what makes mesh membership a
small grant rather than a large one. Access controls, groups, networks and
routes are all in NetBird's **free tier** (5 users / 100 machines); only device
approval and posture checks are paid.

What is deployed today — groups `my-devices` (both laptops, the Windows box,
the phone) and `infra` (forge, grafana, maethril-app, soul-siet):

| policy | source → destination | protocol / ports |
| --- | --- | --- |
| my-devices: remote access | `my-devices ↔ my-devices` | TCP 22, 3389, 5900, 47984, 47989, 47990, 48010 · UDP 47998-48002, 48010 · ICMP |
| my-devices to infra | `my-devices → infra`, **one-way** | ALL |
| infra internal | `infra ↔ infra` | ALL |
| ~~Default~~ | ~~All ↔ All~~ | **disabled** |

**There is deliberately no policy granting `infra → my-devices`,** and none
granting collaborators anything yet. That absence is the access split: these
machines are not merely firewalled from the rest of the overlay, they are
unreachable — and NetBird enforces it *in the data path*, by programming
nftables on each host, not as a dashboard preference. The proof when this was
switched over: ICMP to forge went from 100% packet loss to 0% the moment the
rule naming it was added.

`infra internal` is the loose one. It exists only so that retiring the old
all-to-all `Default` could not break server-to-server traffic (Woodpecker
deploys) that rule had been carrying invisibly. Tighten it once those flows
are enumerated.

**Never disable NetBird's client firewall management.** With it off, no policy
is applied at all and any peer on the tunnel is unfiltered.

### What this does NOT protect

Worth writing down, because it is the gap that survives everything above:
**none of the desktop protocols have a strong credential story.** Sunshine
pairing is a certificate on disk, VNC is the login password, RDP is a Windows
password, Screen Sharing is a macOS password. A compromised machine that is
paired with another can read its screen and inject input.

So keep the set of machines paired for *desktop* access deliberately smaller
than the set that can SSH. Desktop control is the more powerful grant and it has
the weaker credential.

What stands between a hostile overlay peer and this machine if you skip that:
key-only SSH with one permitted user, no root login, no keyboard-interactive
fallback, and Sunshine refusing to stream to anything unpaired. That is a real
defence, not a trivial one — but it is one layer where there should be two.

## Terminal

```bash
ssh sebastianstupak@hestia.netbird.cloud
herdr                   # attach to whatever was left running
```

Keys only — passwords are refused system-wide. To connect from a new machine,
put its public key in `my.remote.authorizedKeys` (`hosts/common/default.nix`)
and rebuild; adding it to `~/.ssh/authorized_keys` by hand works until the next
reinstall and then silently does not.

To add a new machine as a *destination*, collect its host key so there is no
trust-on-first-use prompt:

```bash
# on the new machine
cat /etc/ssh/ssh_host_ed25519_key.pub
# then add it under my.remote.peers in hosts/common/default.nix
```

`zagreus` is not in `peers` yet — its host key has not been collected. Until it
is, connecting to it prompts once.

### Unlocking a locked screen

The machine locks itself after five minutes idle whether or not anybody is
coming back, so this is the normal case, not an edge case:

```bash
ssh sebastianstupak@<host> loginctl unlock-session
```

This works because `modules/home/hyprland.nix` sets hypridle's `unlock_cmd`.
Without it, `loginctl unlock-session` is accepted and does nothing — hypridle is
the thing subscribed to logind's unlock signal, and with no command configured
the event lands nowhere.

Unlocking this way also opens the GNOME keyring, via
`security.pam.services.hyprlock.enableGnomeKeyring`.

## Desktop across three operating systems

The fleet has NixOS, Windows and macOS machines, and **every one of them is both
a client and a target**. No single remote-desktop protocol has a good host on
all three, so there are two. This section is the decision record — the reasoning
is more useful than the conclusion, because the conclusion will change when the
tooling does.

### The matrix

| protocol | Hyprland host | Windows host | macOS host |
| --- | --- | --- | --- |
| **Sunshine / Moonlight** | ✅ excellent | ✅ its best platform | ⚠️ Experimental |
| **VNC** | ✅ wayvnc (wlroots-native) | ✅ UltraVNC / TightVNC | ✅ **built in** |
| **RDP** | ⚠️ nothing mature | ✅ native | ❌ no server exists |

So: **Sunshine for NixOS and Windows, VNC for the Mac**, with VNC also serving
as the universal fallback when Sunshine will not come up.

### Why not one protocol

**Hyprland is the constraint, not the tooling.** It implements the `wlr-*`
protocols but not the full `xdg-desktop-portal` surface that general-purpose
remote desktop software expects. What works on it is wlroots-native: Sunshine's
`wlr` capture backend, and wayvnc.

Checked and rejected:

- **RustDesk** — the obvious "one tool everywhere" candidate, and structurally
  blocked here: it needs portal protocols `xdg-desktop-portal-hyprland` does
  not implement. There is a PR, described upstream as mostly dead.
- **NoMachine 10** — EU company, excellent performance, would have been ideal.
  Officially KDE/GNOME only; users report **blank screens on Hyprland, Sway and
  Niri**. Also discontinued its free edition in v10.
- **Sunshine on macOS** — marked *Experimental* upstream. It is not hopeless:
  hardware encode works via VideoToolbox, and the missing Command key has a
  documented workaround (**Right-Option maps to CMD**). The disqualifier is
  that **Sunshine cannot create a virtual display on macOS** — there is no
  `hyprctl output create headless` equivalent — so a lid-closed Mac has nothing
  to capture. Apple's Screen Sharing works headless and handles ⌘ natively.
- **RDP everywhere** — appealing because every OS ships a client, and RDP is a
  perfectly good protocol when it is not exposed to the internet (its
  reputation is about public exposure, not design). Dead because macOS cannot
  host RDP at all. Worth watching:
  [`lamco-rdp-server`](https://github.com/lamco-admin/lamco-rdp-server), a
  Rust/IronRDP Wayland-native server that explicitly supports Hyprland — but at
  ~34 commits it is far too young for this path, and it would not cover macOS
  anyway.
- **VNC only, everywhere** — genuinely uniform and a legitimate choice. Rejected
  as the default because it would make the two machines we care about most
  worse: no hardware encode on the Windows/macOS legs, no audio, higher latency.
  It is kept as the fallback rather than the primary.

### What to install, per machine

| machine | as a target | as a client |
| --- | --- | --- |
| **NixOS** | nothing — Sunshine + wayvnc are in this config | `moonlight-qt`, plus a VNC client |
| **Windows** | Sunshine, **or** enable native RDP (Pro/Enterprise only) | Moonlight; Microsoft Remote Desktop for RDP targets |
| **macOS** | **System Settings → General → Sharing → Screen Sharing.** Nothing to install | Moonlight; Screen Sharing app or any VNC client |

Netbird's client is the one mandatory install everywhere — without it there is
no route at all.

### wayvnc specifics

Enabled by `my.remote.vnc.enable`. Three things worth knowing:

**Authentication is your normal login password.** The config sets
`enable_pam=true`, which makes wayvnc authenticate against the real account via
PAM. This is deliberate and not just convenience: wayvnc's `enable_auth`
otherwise requires a literal `password=` in its config file, and that file is
generated into the Nix store, which is world-readable. PAM means no new
credential exists anywhere. Username is `sebastianstupak`, password is the one
from `secrets/README.md`.

**It is encrypted, and unauthenticated connections are refused.** The server
offers VeNCrypt (TLS) and RSA-AES and does *not* offer RFB security type 1
("None"). A self-signed certificate is generated on first start into
`~/.config/wayvnc/` (key at 0600) — self-signed because no CA can meaningfully
vouch for a laptop, and the client is always one of ours, so it is a transport
key rather than an identity claim. Clients warn on first connect; that is
expected.

**H.264 only helps with some clients.** `--gpu` enables the OpenH264 RFB
extension, but only **TigerVNC and noVNC** negotiate it. Apple's built-in
viewer and most others fall back to Tight — still works, just software-encoded.
So use TigerVNC when connecting *to* a Nix box if you want the accelerated path.

### Connecting

```bash
# Sunshine (NixOS/Windows targets) — Moonlight, host = overlay IP
# VNC (any target)
vncviewer hestia.netbird.cloud:5900          # TigerVNC; asks for your login password
```

## Desktop (Sunshine)

### First run on a new machine

Sunshine arrives configured by Nix but **unprovisioned** — it has no admin
credentials until someone visits it once. Four steps, in this order, because
two of them have timing traps.

**1. Start it.** Sunshine and wayvnc are both
`wantedBy=graphical-session.target`, and systemd does not retroactively pull a
newly-added unit into an already-running target — so straight after the switch
that first enables them, they are inactive. Log out and back in, or:

```bash
systemctl --user start sunshine wayvnc
systemctl --user is-active sunshine wayvnc     # both: active
```

**2. Wait for the encoder probe.** Under `capture = "kms"` this is now about
**1.6 seconds** — measured 2026-11-02, `08:50:20.877` to
`Configuration UI available` at `08:50:21.910`. It was ~54 s under `wlr`,
because each VA-API codec probe had to round-trip a screencopy frame. Still
worth waiting for the line rather than assuming, since nothing works until it
appears:

```bash
journalctl --user -u sunshine -f | grep -m1 "Configuration UI available"
```

**3. Set admin credentials** at <https://localhost:47990> — accept the
self-signed certificate, then fill in the welcome screen. Localhost only by
design, so the same URL over the overlay returns **403**; that is the setting
working, not a fault.

The password is only for this admin UI. It is regenerable: delete
`~/.config/sunshine/sunshine_state.json` and revisit the page.

**4. Confirm hardware encoding.** Sunshine falls back to a software encoder
silently, so check rather than assume:

```bash
vainfo | grep -c VAEntrypointEncSlice     # want non-zero
journalctl --user -u sunshine | grep -E "va_openDriver|Selected monitor"
#   want:  va_openDriver() returns 0      and  Selected monitor [...]
```

On Intel this needs `intel-media-driver` — `hardware.graphics.enable` does not
provide it, and its absence is exactly how a silent software fallback happens
(see "Things that went wrong"). AMD gets VA-API from Mesa and needs nothing.

The `CUDA` / `nvenc` errors are expected and harmless. On `zagreus` there is no
Nvidia hardware at all; on `hestia` there *is* a discrete RTX A500, but
`hosts/hestia/default.nix` blacklists nouveau precisely so Sunshine stops
probing a CUDA encoder that can never exist. Either way Sunshine says it
itself: *"Ignore any errors mentioned above, they are not relevant."*

### Pairing (once per client)

The web UI is restricted to `origin_web_ui_allowed = "pc"`, so it is not exposed
on the overlay at all. Reach it through the SSH connection you already have:

```bash
ssh -L 47990:localhost:47990 sebastianstupak@<host>
```

Then open <https://localhost:47990> on the client, accept the self-signed
certificate, and set a username and password on first visit. In Moonlight, add
the host by its **overlay name** (`hestia.netbird.cloud`, not the LAN address), and enter
the PIN Moonlight shows into the web UI's PIN page.

Pairing state lives in `~/.config/sunshine/`, not in the Nix-generated config,
so it survives rebuilds.

**The pairing race is gone under `kms`, but know what it was.** Moonlight's
pair request times out after about 56 seconds. Under `wlr` Sunshine spent
roughly 54 probing encoders, so the two windows overlapped almost exactly and a
pairing attempt against a just-restarted Sunshine failed with
`QNetworkReply::OperationCanceledError` and no clue as to why — confusingly the
web UI answers the PIN with `{"status":true}` throughout, because it runs on a
different thread from the pairing state machine. KMS probing takes ~1.6 s, so
the overlap no longer exists. Wait for `Configuration UI available` anyway; it
costs a second and it is the signal, not the clock.

Verified end to end on 2026-11-01: Moonlight paired against the overlay
address, `named_certs` showed the client, and it was then unpaired cleanly.

### Connecting

Moonlight, on the overlay IP. You get the real session: the actual workspaces,
the actual window layout, the same screen someone standing at the machine would
see. `my.remote.output` defaults to `eDP-1`, the laptop panel.

That is a deliberate departure from most Sunshine-on-Hyprland guides, which
create a virtual output and pin workspaces 1–10 to the physical display so the
remote gets a dedicated empty one. Here workspaces 1–9 *are* the orgs
(`modules/home/orgs.nix`), so an empty remote workspace is the opposite of
useful.

### At home: connect on the LAN, not the overlay

`my.remote.lan` (on for every host in `hosts/common`) opens the Sunshine ports —
only those — on wired NICs (`en+`) to clients from `192.168.1.0/24`. At home, add
a **second** Moonlight host entry by LAN IP and use it instead of the overlay one:

| Host | LAN IP | Away from home |
|---|---|---|
| hestia | `192.168.1.128` | `hestia.netbird.cloud` |
| zagreus | `192.168.1.241` | `zagreus.netbird.cloud` |

Pin both with **DHCP static mappings** in OPNsense (Services → DHCPv4 → LAN), or
the entries break on the next lease change. No re-pairing: Moonlight identifies a
host by Sunshine's unique ID, so adding the LAN address attaches it to the
already-paired host.

Why bother when NetBird already reports `P2P host/host` (packets stay on the
switch)? Because the stream still goes through WireGuard: a 1280-byte overlay MTU
that Moonlight's video packets can fragment against, and on the Windows client a
userspace proxy hop (its local ICE endpoint shows as `127.0.0.1`). From a Wi-Fi
client the stream was barely usable. A plain LAN connection avoids all of that.

Verify on the host: `sudo iptables -S nixos-fw | grep 192.168.1.0/24` lists one
rule per Sunshine port.

### When the panel is not capturable

Set `my.remote.headlessOutput = true` and rebuild. This creates a virtual output
named `remote` and streams that instead.

**This also requires `my.remote.capture = "wlr"`**, and an assertion says so
rather than arranging it quietly. A virtual output exists only inside the
compositor, so the KMS backend has nothing to read — and `wlr` is the backend
that crashed the session (see "Streaming killed the whole desktop" below), so
choosing it has to be deliberate.

**One case calls for it:** you want a resolution other than the panel's.

It used to say two, the other being a closed lid, and **that was wrong.**
Measured on hestia 2026-11-02, sampled every second across a 32-second lid
close:

```
001 lid=open    drm=connected enabled=enabled dpms=On hypr_monitors=1 hypr_dpms=1
030 lid=closed  drm=connected enabled=enabled dpms=On hypr_monitors=1 hypr_dpms=1
062 lid=open    drm=connected enabled=enabled dpms=On hypr_monitors=1 hypr_dpms=1
```

The closed-lid samples are byte-identical to the open ones. Nothing turns the
panel off, because nothing is watching the lid: `my.power.remoteAccess` sets
logind to `ignore`, and Hyprland has no `switch:Lid Switch` bind of its own
(the generic advice this came from describes compositors that blank the
built-in panel themselves — Hyprland only does that if you tell it to).

That disproves the old claim, but it only establishes that there is something
*to* capture — the connector, not the plane Sunshine actually reads. The stream
surviving had to be tested separately, because:

- Sunshine's KMS backend captures a **plane**, and its documented failure mode
  is that plane losing its framebuffer — `Couldn't get drm fb for plane [0]`,
  logged roughly sixty times a second behind a black picture.
- Every indicator in that table can stay green while that happens.
- The upstream fix that reinitialises capture after a plane has been empty for
  250 ms ([Sunshine #5885](https://github.com/LizardByte/Sunshine/pull/5885))
  is **not** in the version packaged here, so a black stream would not recover.

**Tested 2026-11-02 and it works.** Lid shut, Moonlight connected from the
Windows machine, interacted with for a stretch, real picture throughout, and
over the whole window:

```bash
journalctl --user -u sunshine | grep -c "drm fb for plane"   # returned 0
```

So lid-closed streaming is confirmed and `headlessOutput` is not needed for it.
Re-run that grep after any Sunshine or Hyprland update — it is the cheap canary
for the plane going empty.

What a closed lid *does* cost is the backlight, which stays at full brightness
(`intel_backlight` 96000/96000) lighting the inside of a shut lid.
`my.power.lidBacklightOff` turns the lamp off and deliberately leaves the
output alone — `dpms off` would stop scanout, which is precisely what KMS
capture reads, so it would trade a lit panel for a dead stream.

It is still the same session and the same compositor — an extra monitor, not a
second login. The output is created by a user unit ordered `before
sunshine.service`, and that ordering is load-bearing: Sunshine's `wlr` backend
reads `output_name` once at startup and caches it, so an output that shows up
later is ignored and it streams the first display it finds instead. The fixed
name matters for the same reason — Hyprland otherwise increments
`HEADLESS-2`, `HEADLESS-3`, … on every create.

## Staying reachable

`my.power.remoteAccess = true` (`modules/nixos/power.nix`) is what keeps the
machine answering while nobody is at it. It stops the two things that suspend it
unattended: the lid, and hypridle's ten-minute idle timer.

**Since 2026-11-03 it is gated on mains** by `my.power.remoteAccessRequiresAC`,
which both hosts set: awake and reachable with the lid shut while charging,
normal suspend on battery. These are laptops rather than desk servers, and the
unconditional version flattens a carried one in a bag with no hibernation
target to fall back on (ext4 root, zram-only swap on both). logind distinguishes
the two natively via `HandleLidSwitchExternalPower`, and hypridle's idle timer
is gated by the same power state with a `systemd-ac-power ||` guard, so the lid
and the timer cannot disagree.

That trade is only safe because a sleeping machine can now come back — see
"Waking it again" below.

Everything from here to that section was written when suspending WAS a dead
end. It is kept because the reasoning is still right about hestia, and because
the correction is instructive: the conclusion was generalised from one machine
to both.

Three separate reasons, **all checked on hestia**:

1. **Wake-on-LAN is a Layer-2 broadcast and the overlay is Layer 3.** The two
   ends of a WireGuard tunnel sit in unconnected broadcast domains, so a magic
   packet cannot cross it. Structural, not a NetBird limitation.
2. **The standard workaround is not set up** — an always-on device on the
   target's LAN that takes your request over the tunnel and emits the magic
   packet locally. This bullet used to say no mesh peer shares hestia's subnet,
   concluded from forge's public endpoint (`159.195.202.232`). **That was
   wrong**: `netbird status -d` shows apollo's ICE endpoint as
   `192.168.1.223:51822` — apollo is on hestia's LAN and is a mesh peer, so a
   relay is available at home. I had simply not checked the right peer.
3. **hestia has no built-in Ethernet**, and this is now conditional too.
   `wlp0s20f3` is the only onboard NIC, so WoL would need WoWLAN —
   firmware-dependent on iwlwifi, and `/proc/acpi/wakeup` lists no entry for the
   wifi device, so it is not an armed wake source. But a USB-C dock adds
   `enp0s13f0u1u1u4` (`r8152`, Realtek RTL8153), and Realtek USB NICs do
   implement magic-packet WoL.

So the honest position is **not set up, and conditionally feasible** rather than
impossible. What would have to hold: hestia docked, the dock's NIC armed for
WoL, and USB power maintained across suspend — which is the shaky link, since
docks commonly drop the device in S3/s2idle. Untested.

And it only ever helps at home. A laptop on café and hotel networks has no
relay there by definition, so the planning assumption away from home stays
"asleep means unreachable" — just not because a relay is unobtainable.

The five-minute *lock* is deliberately untouched — walking away still secures
the screen. The machine just stays awake behind it.

### Broken IPv6 on the LAN killed Moonlight sessions for hours

Diagnosed 2026-11-03 after repeated Moonlight drops that looked like NetBird or
the Ethernet switch and were neither. **The cause was OPNsense advertising an
IPv6 default route it could not route through.**

The shape of it, because the symptom points nowhere near the cause:

```
default via fe80::2e2:69ff:fe8d:f462 dev enp1s0 proto ra metric 100
default via fe80::2e2:69ff:fe8d:f462 dev wlp2s0 proto ra metric 600
```

A default route from Router Advertisements, and **no global IPv6 address on
either NIC** — link-local only. So IPv6 looked usable to every application,
and packets went nowhere. `curl -6` hung the full timeout rather than failing
fast, which is the whole problem: anything resolving AAAA first stalled ~25s
before falling back to IPv4.

NetBird resolves AAAA for its relays and signal server, so it wore this
constantly:

```
lookup signal.netbird.io: i/o timeout
[relay fra1-2] failed to dial via quic: timeout: no recent network activity
failed to dial via ws: Get "https://[2a04:3542:...]:443/relay": context deadline exceeded
```

Every failing address is an IPv6 literal. While NetBird was stuck retrying, the
overlay degraded enough for Moonlight's keepalive to miss, and sessions died
with `100.94.116.120: Ping Timeout` — which reads like a network problem at the
client and is actually a stalled relay dial at the host.

**Why radvd was running at all**, which is the part that matters, because
`{"radvd":{"entries":[]}}` makes it look as though nothing should be:

```
Interfaces -> LAN -> IPv6 Configuration Type = Track Interface (legacy)
                     track6-interface        = WAN
```

`track6` declares "this LAN receives a delegated prefix from WAN, so be its
IPv6 router", and THAT is what registers and starts radvd — independently of
the Router Advertisements page having any entries. Meanwhile WAN (`igb0`) is
`192.168.0.81`, a **private** address, so OPNsense is double-NATed behind
another router at `192.168.0.1`, and it gets IPv6 there by **autoconf/SLAAC**.
SLAAC yields a single *address*, never a delegable *prefix*. So there was
nothing to track and nothing to advertise: radvd started because of `track6`,
found no prefix, and emitted a bare router lifetime.

dnsmasq had `enable_ra: 0` and Kea DHCPv6 was off, so radvd was the only
candidate — confirmed by decoding the RA source's EUI-64 back to
`00:e2:69:8d:f4:62` and matching it to `192.168.1.1`.

**The fix, and it is persistent:** set LAN's IPv6 Configuration Type to
**None** (Interfaces -> LAN -> Save -> Apply changes). Nothing is lost, since
the LAN had no global IPv6 to begin with; reverse it the day WAN actually gets
DHCPv6-PD instead of autoconf.

How to tell it is properly fixed rather than merely stopped: **radvd disappears
from the service list entirely.** Stopping the service leaves it listed with
`running=0`, from where a reboot or a reconfigure can start it again. With
`type6 = None` it is no longer a registered service for this configuration, so
there is nothing left to start.

Measured, before -> after: `curl -6` 10.007s timing out -> 0.007s failing fast;
NetBird's relay and signal timeout errors continuous -> zero; apollo's latency
33 ms -> 4.6 ms. IPv4 untouched throughout (LAN stayed `192.168.1.1/24`, Static
IPv4), and dnsmasq and unbound were never restarted, so DNS and DHCPv4 did not
blink.

- **Do NOT fix this with `accept_ra = 0` on the clients.** It was considered and
  rejected: these are laptops that travel, and that sysctl would break working
  IPv6 on every other network to paper over one broken router. Fix it at the
  router.
This also corrects an earlier claim in this session that OPNsense needed no
changes after switching zagreus to Ethernet. True of the static-port NAT rule —
that is scoped to `LAN net` and keyed on the WireGuard source port, so a new
LAN address changes nothing. But there *was* an OPNsense problem, pre-existing
and affecting wifi too; the cable only added a second broken default route.

### Moonlight drops: two addresses on one subnet made ICE run on guesses

The section above was necessary and is not sufficient. IPv6 is genuinely fixed
— `curl -6` fails in milliseconds, NetBird's relay dials to IPv6 literals now
return `network is unreachable` instantly instead of hanging — and sessions
**still** died afterwards: `100.94.116.120: Ping Timeout` at 2026-11-04 01:23.

**What actually kills a session.** The P2P path to the client is torn down and
rebuilt, and Sunshine gives up during the gap. One drop, timestamped from
`journalctl -u netbird` and `~/.config/sunshine/sunshine.log`:

```
01:22:58  ICE disconnected, set Relay to active connection   (netbird)
01:22:58  reset wg endpoint                                  (netbird)
01:23:24  100.94.116.120: Ping Timeout                       (sunshine)  <- 26s in
01:23:54  configure WireGuard endpoint to: 86.49.241.18:51614 (netbird)  <- 56s hole
```

Sunshine's `ping_timeout` defaults to **10000 ms**, so a hole this size is not
survivable; nothing about the stream was wrong. The counters say how often it
happens — `netbird status` is silent about history, the periodic peer dumps are
not:

```bash
journalctl -u netbird --since today | grep "Dump stat" | tail -3
# apollo, 29h uptime: P2PConnected: 19, SwitchToRelay: 11, SentOffer: 240
```

**Eleven relay fallbacks in 29 hours**, and about 20 `ICE disconnected` events
per day across all peers. Each one is a chance to lose a session, which is why
this reads as "Moonlight disconnects a lot" rather than as a single fault.

**A trigger that looked compelling and is not the cause — read the next
subsection before acting on this one.** The Management stream dies every ~21
minutes, all day, 154 times since this boot:

```bash
journalctl -u netbird --since today | grep "disconnected from the Management service"
# 00:08:27 00:29:28 00:50:55 01:11:45 01:32:43 01:53:39 02:14:28 02:35:26 ...
# Reason: rpc error: code = Unavailable desc = keepalive ping failed to receive ACK within timeout
```

Losing the control plane makes the client re-handshake **every** peer — the
`SentOffer: 240` against `RemoteOffer: 22` is the asymmetry that proves this
machine is the churning side, not the Windows box — and each re-handshake drops
to relay first and re-gathers ICE second. The relay-fallback clusters line up
with that 21-minute cadence to within a minute or two.

**This is normal NetBird behaviour. Do not take it to the gateway.** The
reasoning that sent this toward OPNsense was: gRPC sends its own keepalives, so
the flow is never idle, so a middlebox must be dropping the state. Plausible,
and wrong. One command settled it:

```bash
ssh hestia journalctl -u netbird --since "6 hours ago" \
  | grep "disconnected from the Management service"
# 02:26:15 02:46:39 03:07:37 03:27:55 03:48:29 04:09:30 04:30:25 04:51:01 ...
```

hestia shows the **identical** beat — intervals of 20:06 to 21:21 across
sixteen events. Two different hosts, two independent TCP flows, one metronome.
A NAT state table does not behave like that; a server-side connection max-age
does. It is NetBird recycling its own management streams, and both machines
have been doing it continuously the whole time, including while streaming
worked fine.

**And it is not even correlated with the drops.** Checked directly against the
four breaks measured after the `ping_timeout` change:

```
ICE breaks:            06:01:32  06:07:28  06:09:54  06:21:10
Management reconnects:           06:04:11                      06:25:15
```

Four breaks, two reconnects, none of them aligned. The earlier claim in this
document that the relay-fallback clusters "line up with that 21-minute cadence"
was pattern-matching on hourly bucket counts, and it did not survive being
checked at second resolution. **OPNsense needs no changes for any of this.**

**What is mitigated in this repo:** `ping_timeout = 60000` in
`modules/nixos/remote.nix`. It covers the short renegotiations and nothing more
— see the measurement below, which falsified the margin this paragraph used to
claim.

#### 60 s was not enough, and no host-side number is

Applied and restarted 05:50. Four renegotiations in the half hour that
followed, measured from `reset wg endpoint` to the next
`configure WireGuard endpoint`:

```
06:01:32 -> 06:02:05   33s
06:07:28 -> 06:09:37  129s
06:09:54 -> 06:12:54  180s
06:21:10 -> 06:21:41   31s
```

The 56-second sample this was sized against was the *good* case. Worse, the
host stopped being the side that gives up: `Ping Timeout` vanished from the
Sunshine log entirely, and all four sessions ended as
`Info: CLIENT DISCONNECTED` — a **clean, client-initiated** close. Moonlight
timed out on its own and hung up, and no value on this side can out-wait that.
Raising `ping_timeout` again would buy nothing.

So the lesson is about where the fix has to live, not about the number: a
3-minute hole in the data path cannot be papered over at either endpoint.

#### THE CAUSE: two addresses on one subnet, so ICE runs on guesses

Three commands, run while docked and streaming:

```bash
ss -ulnp | grep 51821        # 0.0.0.0:51821            — ONE unbound socket
netbird status -d            # ICE local: 192.168.1.191 — wlp2s0, WIFI
ip route get 192.168.1.223   # dev enp1s0 src 192.168.1.241 — ETHERNET
```

NetBird has a single UDP socket bound to `0.0.0.0`. The machine holds two
addresses on `192.168.1.0/24`, and the route to the client prefers the Ethernet
one (metric 100 against 600). So NetBird gathers and **signals a host candidate
on the wifi address**, while every packet the kernel actually sends **leaves
from the Ethernet address**.

The peer therefore receives traffic from an address that was never signalled,
and files it as peer-reflexive. That is visible, and it is the tell to look for
next time:

```
ICE candidate (Local/Remote): host/prflx     <- NOT host/host, on one LAN
```

An ICE pair built on a reflexive guess instead of the signalled candidates does
not settle. It re-validates, fails, restarts — every few minutes, forever, and
with no dependence on the control plane, which is exactly why the breaks line
up with nothing. Each restart resets the WireGuard endpoint and relays until a
new path is agreed, giving the 33 s / 129 s / 180 s / 31 s holes above.

It also explains the two observations that previously looked like separate
problems. The resets arriving as `OnRemoteOffer` are the *other* end reacting to
the same asymmetry, not a Windows-side fault — so the 0.78.1-vs-0.82.0 version
gap is almost certainly a red herring; it is worth closing on general
principle, but it is not this. And "docking drops peers onto a relay", recorded
much earlier in this file as a separate curiosity, is this same bug seen from
the other side: plugging in the cable is what creates the second address.

**Fixed in `modules/nixos/laptop.nix`:** `DEVICES_TO_DISABLE_ON_LAN_CONNECT`
and `DEVICES_TO_ENABLE_ON_LAN_DISCONNECT`, which stand the wifi radio down
while a cable is connected. TLP's Radio Device Wizard already installs the
NetworkManager dispatcher hook that does this — `services.tlp.enable` puts
`/etc/NetworkManager/dispatcher.d/99tlp-rdw-nm` in place — and both of its
device lists simply default to empty, so this was one setting away the whole
time. The module comment carries the full reasoning and the failsafe that keeps
it safe on a travelling laptop.

**The controlled comparison, which is the best evidence here.** One machine,
one moment, two peers on the same LAN, and the only difference is which of the
two local addresses ICE happened to settle on:

```
zagreus -> hestia   local .241 (ethernet, MATCHES the route)   host/host    SwitchToRelay:  1
zagreus -> apollo   local .191 (wifi, CONTRADICTS the route)   host/prflx   SwitchToRelay: 15
```

The pair whose local candidate agrees with the egress path is stable; the one
pinned to the wifi address churns fifteen times. Same dual-homing underneath
both. This is also why hestia looked fine while Moonlight did not: nothing
protects a given peer from landing on the wrong address, it is luck, and the
streaming peer lost.

**What this model does NOT explain, recorded so it is not mistaken for
settled:** `forge` is genuinely remote, shows a clean `host/srflx` on `.241`,
and has **84** relay switches — the worst of any peer. So ICE churn plainly has
causes beyond local addressing. It does not touch Moonlight (forge carries no
stream) and it is not a reason to doubt the comparison above, but anyone
re-reading this during the next outage should know the explanation is partial.

**Away from home nothing changes.** The fix is about this machine holding one
address per subnet, not about where the client is, and it is equally correct
with the client on the far side of the internet. The ports stay open on `wt0`
only, which is already the remote configuration — no second Moonlight host
entry, no per-location switching. Expect `srflx/srflx` or a relay instead of
`host/host`, real latency, and renegotiations driven by the path rather than by
local addressing; `ping_timeout = 60000` is worth more there, not less. The one
gateway item that matters for a remote client is the static-port outbound NAT
rule for `51821`, which is already in place (see "Docking drops peers onto a
relay" for why static-port and per-host ports are load-bearing).

**Verify it worked** — not from the absence of complaints, which is how two
wrong diagnoses survived this long:

```bash
ip -4 -br addr show to 192.168.1.0/24   # want ONE line, not two
netbird status -d | grep -A4 apollo     # want host/host, local 192.168.1.241
journalctl -u netbird --since "1 hour ago" | grep -c "ICE disconnected"
```

The last number was running at about 20 a day. If it does not fall sharply,
this diagnosis is wrong too and the `host/prflx` reading is the thing to
re-examine.

**A switch does not apply it — Sunshine is a USER unit.**
`switch-to-configuration` rewrites `/etc/systemd/user/sunshine.service` to
point at the new config, and leaves the running process alone; NixOS restarts
system units, not user ones. Demonstrated on zagreus: Sunshine ran unbroken
from 2026-11-03 00:10:34 across four switches that same night (generations
29-32), holding its original config the whole time. So:

```bash
sudo nixos-rebuild switch --flake .#zagreus
systemctl --user restart sunshine    # kills any live stream — do it before connecting
systemctl --user show sunshine -p ExecStart --value   # want the NEW sunshine.conf hash
```

The same trap applies to every `services.sunshine.settings` change, which is
why it is here and not in a commit message.

#### Applying the fix, and the one-off step it needs

The TLP hook is **event-driven**: it acts on a NetworkManager interface up/down
event and does not reconcile existing state. So a `switch` on a machine that is
*already* docked and dual-homed changes nothing until the next cable event.

```bash
sudo nixos-rebuild switch --flake .#zagreus
nmcli radio wifi off      # once, to reach the state the hook will now maintain
```

That second line **drops the live Moonlight session**, because the ICE pair in
use is the one on the wifi address. It comes back on the Ethernet address and
should then stay. From then on it is automatic: unplug re-enables the radio,
plug in stands it down.

#### Deliberately NOT done

- **Nothing on OPNsense.** The 21-minute Management reconnect is normal and
  hestia does it identically; the static-port outbound NAT rules are correct
  and unrelated. There was no gateway fault here at any point.
- **`my.remote.lanClients` — opening Sunshine's ports on a physical NIC** so
  Moonlight could reach `192.168.1.241` directly and skip the overlay
  entirely. This was drafted as the durable answer *while the cause was still
  unknown*, and it is worth recording why it was then dropped rather than
  shipped: it was a workaround for ICE instability, and the ICE instability had
  a cause that is fixable without opening anything. Taking the exposure —
  ports reachable from any foreign `192.168.1.0/24`, which is a common subnet
  — to route around a bug one setting away from being fixed is a bad trade.
  Reconsider only if `host/prflx` persists with a single address on the subnet.
- **Raising `ping_timeout` further.** 60 s stays as a cushion for short
  renegotiations; see above for why no host-side number is a fix.

### Waking it again

**ZAGREUS IS NOT HESTIA HERE, and the section above gets it wrong.** Point 3
is about hestia's missing onboard Ethernet, and the conclusion drawn from it —
"conditionally feasible", needs a dock, "the shaky link is USB power across
suspend" — was generalised to both machines. None of it applies to zagreus:

```
enp1s0   Realtek RTL8111/8168   driver r8169   c0:18:03:5f:6a:3d
/proc/acpi/wakeup:   NIC   S5   *enabled
```

Onboard Gigabit, already an armed ACPI wake source for S5. No dock, so no USB
power question. `my.power.wakeOnLan = [ "enp1s0" ]` in `hosts/zagreus/` arms it
for magic packets, and apollo at `192.168.1.223` is the LAN peer that can send
one. Needs a cable in the socket — `/sys/class/net/enp1s0/carrier` is `0`
without one, and then WoL does nothing.

**Two things would have silently undone it**, and both were found by reading
rather than by failure:

- **TLP disables WoL by default.** Its `defaults.conf` ships `WOL_DISABLE=Y`
  and nothing overrode it, so arming the interface alone would be stripped back
  off at boot and on every power transition. `my.power.wakeOnLan` sets
  `WOL_DISABLE=N` alongside arming the link, which is why it is one option and
  not two settings to remember.
- **The mechanism is a `.link` file, not a service.** NixOS writes
  `/etc/systemd/network/40-enp1s0.link` with `WakeOnLan=magic`. That looks like
  it needs systemd-networkd, which is **disabled** here in favour of
  NetworkManager — but `.link` files are applied by **systemd-udevd**, via
  `80-net-setup-link.rules` → `IMPORT{builtin}="net_setup_link"`, on every net
  device add. So it works without networkd. Verified by reading the rule, since
  the failure mode would be a machine that simply never wakes.

NetworkManager can re-apply its own per-connection `wake-on-lan` on activation;
its default leaves the device alone, so nothing is configured for it. If WoL is
armed and still does not survive a reconnect, check
`nmcli c show <conn> | grep wake-on-lan`.

**Plugging the charger in also wakes it**, and that needs no configuration at
all: the AC adapter is already an armed wake source
(`/sys/devices/platform/ACPI0003:00/power_supply/AC` reads `enabled`), as is the
lid switch (`PNP0C0D`). Whether the firmware actually emits the event on
plug-in is vendor-specific and **untested** — suspend on battery, plug in, see
if it comes back.

Once it is awake on mains with the lid still shut, nothing re-suspends it:
logind acts on lid *events* rather than lid state, so an already-closed lid
generates nothing new, and the idle guard short-circuits on AC.

**Awake is not the same as reachable.** `netbird-resume.service`
(`modules/nixos/netbird.nix`) does `systemctl try-restart netbird.service` on
the way out of every sleep target, because resume invalidates the ICE
candidates the peer advertised before suspending — the same mechanism as
"Docking drops peers onto a relay" above, where a stale peer sat `Relayed` with
`-/-` endpoints for about fifteen minutes. Note the evidence: that duration is
**measured for docking and inferred for resume**. If a resume is ever seen
coming straight back as P2P, the unit can go.

Verify, with root and a cable:

```bash
sudo ethtool enp1s0 | grep Wake-on          # want: Wake-on: g
# then from apollo, with zagreus suspended:
wol c0:18:03:5f:6a:3d
```

**Verify it actually took effect**, because the file saying so is not enough:

```bash
busctl get-property org.freedesktop.login1 /org/freedesktop/login1 \
  org.freedesktop.login1.Manager HandleLidSwitch      # want: s "ignore"
```

nixpkgs ships systemd-logind with `restartIfChanged = false` (restarting it
would tear down the session) and leaves `reloadIfChanged` at the global default
of false — so a switch used to write the new `logind.conf` while the running
daemon kept the old values until the next reboot. `modules/nixos/power.nix` now
sets `reloadIfChanged = true`; logind advertises `CanReload=yes` and re-reads
its config in place without dropping sessions. If `busctl` disagrees with
`/etc/systemd/logind.conf`, run `sudo systemctl reload systemd-logind`.

**The cost:** a laptop that will flatten its battery if left closed in a bag.
That is exactly the failure hibernation exists to fix (`docs/POWER.md`), and
turning this on gives it up. Leave it off on a machine you only carry.

`my.power.lidBacklightOff` takes back the easy part of that cost — the panel
was staying lit behind the closed lid at full brightness — but not the hard
part, which is the machine being awake at all.

**On hestia there is no middle ground available.** `suspend-then-hibernate`
would be the right answer, and `my.power.hibernate.enable` asserts an encrypted
root; hestia's is plain `ext4` on `nvme0n1p2` with no LUKS device declared. So
the realistic choice there is "awake and reachable" or "plain suspend and
unreachable, losing the session if the battery runs out". Encrypting the root is
the prerequisite for anything better — see `docs/POWER.md`.

## Adding a machine

The bare-metal install is `docs/INSTALL.md`. This is only the remote-access
wiring, and it assumes the machine already boots this config.

**For an ordered checklist rather than reasoning, see `docs/ZAGREUS.md`** — it
walks the same ground as a bring-up sequence, with the verification commands
and the AMD-specific unknowns, and is written to serve as the template for
machine #3.

Most of it is automatic now. **NetBird enrolment needs nothing**: the setup key
is in sops, `services.netbird.clients.default.login.setupKeyFile` hands it to
the daemon, the key auto-joins `my-devices`, and the policies apply the moment
it does. A reinstalled machine rejoins on first boot with nobody at the
keyboard. What follows is the part that still needs a decision or a key.

**Before the first boot** — from the password manager you need
`netbird/setup-key` only if the machine is being installed from scratch and
cannot yet decrypt sops (its host key is not a recipient until you enrol it,
which is `docs/INSTALL.md` step 6 and the lockout it warns about).

**1. Give it a WireGuard port.** In `hosts/<name>/default.nix`:

```nix
services.netbird.clients.default.port = 51822;   # next free; see modules/nixos/netbird.nix
```

Not cosmetic — two peers sharing a port collide under the gateway's
static-port NAT rule and one falls back to a relay. The allocation table lives
in `modules/nixos/netbird.nix`.

**2. Add a matching outbound NAT rule** on the gateway (Firewall → NAT →
Outbound): duplicate an existing NetBird rule and change its source port.

> Worth doing once, at machine #3: replace the per-machine rules with a single
> rule pointing at a **port alias** (Firewall → Aliases → type `Port`, content
> `51820-51829`). The source-port field rejects a literal range but accepts an
> alias, so after that a new machine needs no firewall change at all — just the
> next port in `hosts/<name>/`.

**3. Trust it, and let it trust you.** In `hosts/common/default.nix`:

```bash
# ON the new machine
cat /etc/ssh/ssh_host_ed25519_key.pub   # -> my.remote.peers.<name>.publicKey
cat ~/.ssh/id_ed25519.pub               # -> my.remote.authorizedKeys
netbird status                          # -> its FQDN, for peers.<name>.hostNames
```

Agent forwarding is off, so each machine needs its own key rather than
borrowing one over the wire. List them all in `allowed_signers` so commits stay
verifiable.

**4. Pair desktops, selectively.** Sunshine pairing is per direction and cannot
be declared — see "Pairing" above, and wait a minute after any Sunshine restart
or the pair request times out. Pair only the pairs you actually want: a paired
client can inject input, which is a bigger grant than SSH.

**5. Record its secrets.** `<host>/login-password`, `<host>/sunshine-web-ui`,
`<host>/ssh-key-passphrase` — the per-host items in `secrets/README.md`. None
of them can be recovered from the repo.

Nothing else is per-machine. The firewall scoping, SSH hardening, Sunshine,
wayvnc, the no-suspend policy and the NetBird group membership all come from
`hosts/common` and apply the moment the machine boots this config.

## Things that went wrong, or nearly did

### Streaming killed the whole desktop (2026-11-02)

The first real Moonlight connection from `apollo` took `hestia`'s session down
with it, and the reason the symptom was unrecognisable is that it surfaced four
layers from the cause. Written out in full because every layer is misleading on
its own.

What was actually seen: *"Hyprland is in safe mode and says it is using an
autogenerated config."* That is neither a config problem nor something you fix
by editing config.

Working backwards:

1. `02:24:04` Moonlight connects. Sunshine picks `h264_vaapi` on the Intel
   iGPU, the vaapi vendor line reads `Intel iHD driver` — everything correct.
2. `02:24:14` `Error: Couldn't import RGB Image: 0000300C`, then
   `Error: Could not convert image`. `0x300C` is `EGL_BAD_PARAMETER` (not
   `EGL_CONTEXT_LOST`, which is `0x300E` — several forum threads get this
   wrong). Sunshine allocates the screencopy buffer itself, and neither side
   could import it.
3. Sunshine recreates the encoder and re-issues the capture. Hyprland fails the
   same import: `[EGL] Command eglCreateImageKHR errored out with
   EGL_BAD_PARAMETER (0x12300): plane attribute(s) missing`.
4. `02:24:16` Hyprland 0.55.4 **does not survive that failure.** It destroys a
   partially-constructed `CGLRenderbuffer` and segfaults:
   `Screenshare::CScreenshareFrame::copyDmabuf` →
   `IHyprRenderer::beginRender` → `getOrCreateRenderbuffer` →
   `~CGLRenderbuffer` → SIGSEGV. The crash report is in
   `~/.cache/hyprland/`; `coredumpctl` shows pipewire, waybar, swaync, the
   portal, hyprpaper and every open window going down in the same second.
5. Hyprland restarts, notices the previous session crashed, and enters **safe
   mode** — which by design refuses to load your config and falls back to an
   autogenerated one. Hence the message. Safe mode is not sticky: the next
   clean session loads the real config again, so there is nothing to undo.

**Fixed by `my.remote.capture = "kms"`** (the default now), which removes the
possibility rather than reducing it: Sunshine reads the framebuffer through
DRM/KMS and Hyprland's screenshare code is never entered at all, so an
unimportable buffer fails inside Sunshine where it belongs. The cost is
`capSysAdmin`, above.

Worth knowing if you are tempted back to `wlr`:

- **There is no upstream fix to wait for.** No issue is filed against Hyprland
  for this null-deref; the closest tracked relatives are a
  [SIGBUS in screencopy shm capture](https://github.com/hyprwm/Hyprland/issues/16388)
  and a [crash-on-monitor-change discussion](https://github.com/hyprwm/Hyprland/discussions/14857)
  with the same partially-constructed-renderbuffer shape.
- **The import failure itself looks size-dependent.** The nearest report
  ([jaehho/dotfiles#44](https://github.com/jaehho/dotfiles/issues/44)) hit the
  identical `0000300C` on a large native-mode output and had it import cleanly
  at `1920x1080@60` scale 1. `hestia`'s panel is `2560x1600@120`. So
  `my.remote.headlessOutput` with a modest pinned mode is the plausible way to
  make `wlr` work — at the price of streaming an empty workspace instead of the
  real session, which is the arrangement this setup deliberately rejects.
- Sunshine knows about this class of problem on its own side: it has a
  `[wayland] GBM buffer has unsupported plane count` error string for exactly
  the buffers it dislikes.

### Sunshine's config file is read-only, so its web UI cannot save

The unit runs `sunshine /nix/store/…-sunshine.conf`. That path is in the Nix
store, so **anything you change in the Settings pages of the web UI cannot be
written back**. Every setting has to come from `services.sunshine.settings` in
`modules/nixos/remote.nix`. There may also be a leftover zero-byte
`~/.config/sunshine/sunshine.conf`; it is not read and can be deleted.

Pairing state is different and does persist — it lives in
`~/.config/sunshine/sunshine_state.json`, not in the config file.

### Caps Lock and the layout did not follow you between keyboards

**Symptom:** you connect with Moonlight, start typing, and everything is in
capitals. Pressing Caps Lock on the client fixes it for that session; next time
it is back. The laptop's own Caps Lock light says nothing either way. Same cause
makes the Alt+Shift US/SK toggle look intermittent.

**Cause:** Hyprland keeps caps lock, num lock *and* the active layout **per
keyboard device**, and hands the focused window the state of whichever device
sent the key. This machine has two keyboards whether you like it or not — the
built-in one, and the uinput keyboard Sunshine creates for Moonlight
(`libvirtualhid-keyboard`, made once when `sunshine.service` starts and
outliving every stream). So you can be caps-locked over Moonlight and not at the
laptop, or on SK at the laptop and US over Moonlight, at the same time. Moonlight
forwards the Caps Lock *keypress* and never the *state*, so the client cannot
tell the host it disagrees. Full mechanism, source references and measurements:
`modules/nixos/keyboard.nix`.

Upstream has closed both reports of the per-device behaviour
(hyprwm/Hyprland#3897, #9560) as not planned, and it is still unfixed in
0.56/0.57. Hyprland also exposes no dispatcher that could set a keyboard's lock
state from outside — `hyprctl switchxkblayout all <index>` converges the layout
(`all next` does **not**; it advances each device's own index), but there is no
equivalent for locks.

Do **not** reach for `switchxkblayout` to repair a lock: it sets the group by
feeding the *cached* modifier state back through `xkb_state_update_mask`, so on a
keyboard with a stale cache it writes the phantom lock into the live state. Fine
for switching layouts, actively harmful as a fix.

**Fixed** by removing the second keyboard: `services.keyd` grabs the two devices
anyone types on and re-emits both through one virtual keyboard, so the
compositor sees a single keyboard with a single caps lock, num lock and layout.
Declared as `my.keyboard.mergeIds` in `hosts/common/default.nix`. keyd is used
purely as a multiplexer — `[main]` is empty and every keycode passes through
untouched, so xkb still owns the layout exactly as before.

`caps:none` was tried first and reverted. It does make a divergent lock
unreachable, but it does so by deleting the key, and Caps Lock is in regular use
here.

**A second, separate bug produces the symptom you actually notice** — caps
appearing on the moment you connect, and one window disagreeing with another.
`CSeatManager::setKeyboardFocus` ORs *every* keyboard's **cached** locked state
into the modifiers it sends a newly focused surface. A keyboard with a stale
cache therefore tells every window "Caps Lock is down" as it takes focus, and
the window believes it until a real modifier event arrives — so you type
capitals "until it starts working", and two windows hold different answers.

Caches go stale *because of* the merge: `m_modifiersState` is refreshed only by
events from that device, and a grabbed keyboard never sends Hyprland another
one. Whatever was in the cache when keyd first grabbed it is frozen there.

This is self-correcting from a clean start — with keyd already running, Hyprland
builds each grabbed keyboard with a zeroed cache and nothing can change it. But
clearing one that is *already* frozen needs a new device object. A keymap change
does not do it (`updateXKBTranslationState` makes a fresh `xkb_state` and never
touches the cache). Either log out and back in, or re-create the device node and
keep the session:

```bash
echo -n serio0 | sudo tee /sys/bus/serio/drivers/atkbd/unbind
echo -n serio0 | sudo tee /sys/bus/serio/drivers/atkbd/bind
```

**Confirmed fixed 2026-11-07**, with the rebind above, on a live Moonlight
session — so this is the real input path and not a simulation. What a newly
focused window is told on enter, read with `wev`:

```
before:  locked: 00000012: Lock Mod2        after:  locked: 00000000
```

and every keyboard reporting `caps=False num=False`, zero off-focus
contributors. `Mod2` is Num Lock, which nothing but the stale built-in keyboard
had set — that is what identified the culprit in the first place.

Two things learned from running it, both of which look wrong and are not:

- **keyd re-grabs the recreated node by itself** (its `inotify` watch on
  `/dev/input/`), so there is no need to restart it. A third `DEVICE: match` line
  for the same `0001:0001` appears in its log; that is the new node, not a
  duplicate grab.
- **The recreated keyboard briefly shows `main=True`** before keyd grabs it,
  because one stray event lands in that window. It reads exactly like
  double-delivery. It is not — poll `main` for a few seconds and it settles back
  on `keyd-virtual-keyboard`:

```bash
for i in $(seq 1 10); do hyprctl devices -j \
  | jq -r '.keyboards[]|select(.main)|.name' ; sleep 0.6; done
```

Spot a phantom by looking for a keyboard with a lock set that you are not typing
on:

```bash
hyprctl devices -j | jq -r '.keyboards[] | select(.capsLock or .numLock)
  | "\(.name) caps=\(.capsLock) num=\(.numLock) main=\(.main)"'
```

**Checking it:**

```bash
# Should list ONE typing keyboard (keyd's) instead of the built-in plus
# libvirtualhid-keyboard.
hyprctl devices | sed -n '/^Keyboards:/,$p' | grep -E '^\t\t[a-z]|capsLock|numLock|layout index'

systemctl status keyd            # not running => nothing grabbed, old behaviour
keyd check /etc/keyd/merged.conf # parse the config without applying it
```

**Do not trust `hyprctl devices` for lock state.** It prints
`m_modifiersState`, a cache refreshed only by the next event *from that device*,
so a keyboard nobody has touched goes on reporting a lock that is already gone.
The only honest test is what an application receives:

```bash
nix shell nixpkgs#wev --command wev     # focus its window, then type
```

The caps LED is a weak witness too — `updateKeyboardsLeds` pushes the
*event-source* keyboard's LEDs to every keyboard, and the hotkey devices are
deliberately not merged, so pressing brightness while caps lock is on briefly
blanks the light until the next letter. The state is correct throughout.

**If keyd ever strands the keyboard**, it does not take SSH with it: the overlay
route does not pass through keyd, so `sudo nixos-rebuild switch --rollback` is
always reachable from another machine. And keyd grabs nothing unless it starts
with a valid config, so a failure to start degrades to the old behaviour rather
than to no keyboard.

### The rest

- **The overlay is not implicitly trusted by the firewall.** With
  `networking.firewall.allowedTCPPorts` empty, port 22 is blocked on *every*
  interface including `wt0`, sshd listening or not. The per-interface rules are
  mandatory, not belt-and-braces. This is the single most common way this setup
  appears broken.
- **`hardware.graphics.enable` does not give you VA-API on Intel**, and this is
  the one thing that actually was broken. Mesa ships Gallium's VA-API drivers,
  so the AMD machine had working hardware video all along; Intel's lives in a
  separate package nothing was pulling in, so `iHD_drv_video.so` was simply
  absent and libva failed with "unknown libva error". Sunshine then failed
  *every* encoder — nvenc, vulkan, vaapi — which leaves nothing but a software
  encoder, i.e. the one thing it exists to avoid. Fixed by
  `hardware.graphics.extraPackages = [ pkgs.intel-media-driver ]` in
  `modules/nixos/desktop.nix`. Check with `vainfo`: you want
  `VAEntrypointEncSlice` lines, not just `VAEntrypointVLD`.
- **`capSysAdmin` follows the capture backend, and is now ON.** It is what
  DRM/KMS capture needs, and `my.remote.capture` defaults to `kms` since the
  wlroots path segfaulted the compositor (see "Streaming killed the whole
  desktop" below). The capability applies to the whole binary and breaks
  launching applications as the ordinary user — affordable only because nothing
  here asks Sunshine to launch anything; Moonlight streams the session that is
  already running. Setting `my.remote.capture = "wlr"` turns it back off and
  re-arms that crash.

  **Do not be talked out of it by the monitor list.** KMS capture is *not*
  optional about this capability, but the obvious check says it is: without the
  capability Sunshine still enumerates displays perfectly —
  `Monitor 0 is eDP-1: AU Optronics 0x6DA8` — so the one line you would read to
  confirm KMS works looks fine. Capture fails one step later, and totally:

  ```
  Error: Couldn't get handle for DRM Framebuffer [330]: Probably not permitted
  Error: Unable to initialize capture method
  Error: Platform failed to initialize
  Error: Video failed to find working encoder     # every encoder, software included
  ```

  Measured 2026-11-02 by running the unwrapped binary against the same config.
  With the wrapper in place the log instead reads
  `has_elevated_privileges found effective cap:21` (21 is `CAP_SYS_ADMIN`),
  followed by `Found monitor for DRM screencasting` and
  `Found H.264 encoder: h264_vaapi [vaapi]`. Those last two are the lines that
  actually mean capture works.

  **Open problem — the grant stops working after a switch.** Straight after a
  boot the unit logs `effective cap:21`. After the rebuilds of 2026-11-02 the
  same unit logged `Failed to gain CAP_SYS_ADMIN` instead — with the same
  `ExecStart`, `/run/wrappers/bin/sunshine` still carrying
  `cap_setpcap,cap_sys_admin=p`, `NoNewPrivileges=no`, `cap_sys_admin` in the
  bounding set and `/run/wrappers` not `nosuid` — **and KMS capture streamed
  anyway.** So there is a second route to the DRM framebuffer that sometimes
  works without the capability, and it is not dependable: the unwrapped test
  above failed outright on the same machine the same day.

  A reboot restored the grant. Don't let a working stream reassure you — check:

  ```bash
  journalctl --user -u sunshine -b | grep -E "effective cap:21|Failed to gain"
  ```

  If it needs chasing, suspect the wrapper's capabilities being lost across the
  second exec into `bin/.sunshine-wrapped` (ambient vs permitted), not this
  config.

### Log noise that is expected, not broken

Sunshine probes every encoder at startup and says so itself — "Ignore any errors
mentioned above, they are not relevant." Specifically:

- **`Failed to create a CUDA device` / `Cannot load libcuda.so.1`** — the nvenc
  probe. `zagreus` has no Nvidia GPU; `hestia` has an RTX A500 whose driver is
  blacklisted (`hosts/hestia/default.nix`), which is what stops the probe
  finding a device to fail against. The probe is left in place rather than
  pinning `encoder = "vaapi"`, because auto-detection is self-healing if the
  hardware ever changes and the cost is about two seconds of benign log at
  session start.
- **`No usable encoding entrypoint found for profile VAProfileAV1Profile0`** —
  Raptor Lake decodes AV1 but does not encode it. Sunshine falls back to
  `hevc_vaapi`, which is what you want anyway.
- **`EGL: context priority set to HIGH but CAP_SYS_NICE capability is
  missing`** — Sunshine asks for a high-priority GL context and does not get
  one. Capture works regardless; it may matter for smoothness under heavy load.
  Not granted because the capability cannot be given to a *user* systemd unit
  via `AmbientCapabilities`, and the alternative is overriding the module's
  `ExecStart` to point at a hand-rolled wrapper. Revisit if the stream stutters
  while the CPU is busy.
- **Startup used to take around a minute, and no longer does.** Under `wlr`
  each VA-API codec probe cost ~14 s because it round-tripped a screencopy
  frame; under `kms` the whole probe is ~1.6 s, so Sunshine is connectable
  almost immediately after login. If you ever see minute-long startups again,
  that is a sign something put the capture backend back to `wlr`.
- **`avahi::entry_group_new() failed: Not permitted`** is Sunshine noticing it
  may not advertise itself over mDNS, and carrying on. That is the intended
  state — see the mDNS note above.
- **`Device does not support encoding av1!` / `Could not open codec
  [av1_vulkan]`** — the AMD counterpart of the Raptor Lake entry above. Renoir
  has no AV1 encoder, so the Vulkan probe fails and `h264_vulkan` is chosen,
  which is what the session actually uses ("Vulkan encode using GPU: AMD Radeon
  Graphics (RADV RENOIR)").
- **`Invalid value at rbsp_stop_one_bit` / `Failed to read unit 4 (type 12)` /
  `Couldn't read packet`**, always as a trio, once per encoder init — ffmpeg
  parsing the trailing SEI of the probe bitstream Sunshine just generated. It
  is emitted on every successful session start on `zagreus`, which is the
  reason it is written down: it appears *immediately before* a stream that then
  works perfectly, so it reads like the cause of a drop and is not.
- **`Couldn't find monitor [0]`**, two or three times at startup, followed by
  `Monitor 0 is eDP-1: …` — the KMS backend enumerating cards. It probes
  `/dev/dri/card0` (the display-less node) before `card1`, finds nothing, and
  says so. The `Monitor 0 is …` line a second later is the one that tells you
  capture is healthy.
- **Black frames are an Nvidia problem**, not a Hyprland one: the `wlr` backend
  cannot read Nvidia's tiled framebuffer layout. Neither machine *renders* on
  one — `hestia`'s RTX A500 has no display outputs wired to it and its driver
  is blacklisted, so Hyprland renders on the Intel iGPU and encodes with iHD.
- **Sunshine's user unit needs `graphical-session.target` to actually be
  reached.** The usual complaint on Wayland window managers is that it never
  starts because nothing starts that target. `programs.hyprland.withUWSM`
  (`modules/nixos/desktop.nix`) is why that does not apply here — if Sunshine
  ever silently fails to start, check that first.
- **mDNS publishing is off on purpose.** The Sunshine module would turn it on,
  advertising this host's name and the fact that it runs a remote-desktop
  server on every network it joins. Nothing here uses discovery — pairing goes
  through an SSH tunnel to localhost and Moonlight connects by overlay IP — so
  it was pure cost. Printing is unaffected: that needs avahi *browsing*, which
  stays on; only *publishing* is disabled.
- **`nixpkgs`' Sunshine module is a moving target** —
  [#433058](https://github.com/NixOS/nixpkgs/issues/433058) tracks module and
  settings limitations, and [#475181](https://github.com/NixOS/nixpkgs/issues/475181)
  was a release-to-release breakage. Worth checking before blaming this config.

## Not used, and why

- **RustDesk** is structurally blocked here, not merely immature: it needs
  portal protocols `xdg-desktop-portal-hyprland` does not implement.
- **xrdp** is X11-only.
- **wayvnc** works and is genuinely useful for *looking* at a session that has
  gone wrong, but it is software-encoded and not pleasant for real use.
- **Netbird's own SSH server** (`netbird up --allow-server-ssh`, native OpenSSH
  integration since 0.60) would remove key management entirely — identity-aware
  auth through the IdP, mapped to local users. Genuinely attractive for three
  machines. Not used because it moves authorization from this repo's
  `authorized_keys` to the management plane, which is a different trust model
  from the one `core.nix` argues for. Reconsider if client key distribution
  across three operating systems becomes the annoying part.
