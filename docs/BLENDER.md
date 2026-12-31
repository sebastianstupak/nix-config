# Blender + MCP

Blender, and the bridge that lets Claude Code drive it. Declared in
[`modules/home/blender.nix`](../modules/home/blender.nix); the MCP server is
packaged in [`pkgs/mcp-for-blender/`](../pkgs/mcp-for-blender/package.nix).
This doc is the part a rebuild cannot do for you.

## How the two halves fit

```
claude (Claude Code)  ──MCP stdio──>  mcp-for-blender  ──TCP localhost:9876──>  Blender
                                      (a Nix package)                           (the addon)
```

The MCP server is spawned by the client on demand and is short-lived. The
socket is opened by the **addon inside Blender**, so nothing works until
Blender is running — the server reports `Failed to connect to Blender:
Connection refused` otherwise, which is the expected message, not a fault.

Both halves come from one pinned derivation. That matters more than it looks:
the server refuses to speak to an addon whose protocol version it does not
recognise, and upstream's documented install path (`uvx mcp-for-blender
install-addon`) updates the two independently, so the usual failure mode with
this project is a version skew nobody chose. Here the pair moves only when
`version` in `pkgs/mcp-for-blender/package.nix` is edited.

## What is already declarative

Nothing in this list needs doing by hand:

- Blender itself, from nixpkgs.
- The addon, linked into `~/.config/blender/<version>/scripts/addons/`.
- **The addon being enabled.** Normally a checkbox stored in the binary
  `userpref.blend`; here a startup module in
  `~/.config/blender/<version>/scripts/startup/` enables it on every launch,
  GUI included. So a fresh machine — or one whose `~/.config/blender` was
  deleted — comes up with it on.
- The MCP server's registration in Claude Code, with safe mode on and
  telemetry off.

Check it took: open Blender, press `N` in the 3D viewport, and look for the
**MCP for Blender** tab in the sidebar. It should say the server is running —
the addon starts listening on launch by itself.

## What stays manual

**API keys for the optional services.** Poly Haven (free HDRIs, textures and
CC0 models) needs none. Sketchfab, Poly Pizza, and the generation backends
(Tripo, Meshy, Hunyuan3D, Hyper3D Rodin) each want their own key, entered in
the sidebar panel or exported as `BLENDERMCP_<SERVICE>_API_KEY`. None of them
are set up here; add a key to `secrets/` and pass it through the module's
`env` if one becomes routine.

**The Poly Haven / generation toggles** in the sidebar. Off by default, and
they are per-scene properties, so they live in the `.blend`.

**Turning off auto-start.** The listening socket comes up with Blender. To
change that, untick *Auto-Start Server* in the sidebar and
`File → Defaults → Save Startup File` — it is a scene property, so that is the
only place it can be made to stick.

**Updating.** Bump `version` and the `hash` in
`pkgs/mcp-for-blender/package.nix` (get the hash from
`nix-prefetch-url https://files.pythonhosted.org/.../mcp_for_blender-<v>.tar.gz`
piped through `nix hash convert --hash-algo sha256`). The addon's in-app
"update" button cannot work — it writes to its own file, which is a read-only
store symlink. That is the intended direction.

## Security, stated plainly

**The point of this integration is arbitrary code execution inside Blender.**
`execute_blender_code` runs Python the model wrote, in your Blender process,
with your user's permissions. Two consequences worth knowing:

1. **The addon's socket is unauthenticated.** It is bound to `localhost`, but
   any process running as you can connect to port 9876 and execute code in
   Blender while it is open. Blender running is the exposure; closing it closes
   the hole.
2. **Safe mode is on, and is not a sandbox.** `BLENDER_MCP_SAFE_MODE=1`
   (set in the module) runs upstream's AST allowlist over every script before
   it crosses the socket: no `eval`/`exec`/`__import__`, no `os`/`sys`/
   `subprocess`/`socket` imports, no handlers, timers or drivers, no addon
   installs or script-path changes. Renders, imports/exports and file saves
   pass. It exists because asset names and descriptions fetched from Poly Haven
   and Sketchfab land in the model's context, so a prompt injection there could
   otherwise steer it into writing something hostile that gets approved without
   being read. It guards **the MCP path only** — a local process talking to the
   socket directly is unaffected.

   If a legitimate script is ever refused, drop `BLENDER_MCP_SAFE_MODE` from
   the module's `env` — deliberately, knowing the above.

And the ordinary one: **save your work before asking for anything structural.**
The model edits the live scene, and there is no undo across the socket.

## Troubleshooting

| symptom | cause |
| --- | --- |
| `Failed to connect to Blender: Connection refused` | Blender is not running, or the addon is disabled. Start Blender; check the sidebar tab exists. |
| No **MCP for Blender** tab in the sidebar | The startup module did not enable it. Run `blender` from a terminal and read stderr — `Add-on not loaded: "blender_mcp"` names the real error. |
| `addon on disk is outdated (expected protocol N)` | A stale imperative install is shadowing this one. Look for `blender_mcp.py` under a *different* version directory in `~/.config/blender/` — delete it; only the Nix-managed one should exist. |
| The addon is there but under the wrong version dir | nixpkgs moved to a new Blender series. The module derives the path from `pkgs.blender.version`, so a rebuild fixes it; the old directory is left behind and can be deleted. |
| Tools time out mid-operation | A modal operator in Blender (a dialog, a transform in progress) blocks the addon's queue. Get Blender back to an idle viewport. |

Do not run two MCP clients against one Blender — a second server will connect
to the same socket and the two conversations interleave in one scene.
