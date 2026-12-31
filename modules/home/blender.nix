# Blender, and the MCP bridge that lets Claude Code drive it.
#
# The integration has two halves that must stay in step: an addon inside Blender
# that opens a line-protocol socket on localhost:9876, and an MCP server the
# Claude Code client spawns, which connects to that socket. The server refuses
# to talk to an addon whose protocol version it does not recognise, so the two
# are installed from ONE pinned derivation (pkgs/mcp-for-blender) rather than
# upstream's `uvx mcp-for-blender install-addon`, which fetches whatever PyPI
# serves that day and copies the addon into place imperatively.
#
# Everything here is declarative on purpose, including enabling the addon —
# Blender normally records that in userpref.blend, a binary file no Nix
# expression can write. See docs/BLENDER.md for the parts that stay manual
# (API keys for the asset/generation services, the Start/Stop panel) and for
# what the socket means for security.
{
  lib,
  pkgs,
  ...
}:
let
  mcpForBlender = pkgs.callPackage ../../pkgs/mcp-for-blender/package.nix { };

  # Blender keys its user config by major.minor and ignores directories for
  # other versions, so this must track the package rather than be written out:
  # a nixpkgs bump to the next series would otherwise silently leave the addon
  # installed under the old version's path and Blender would start without it.
  blenderDir = lib.versions.majorMinor pkgs.blender.version;

  # A legacy single-file addon (bl_info, Blender 3.0+), which is still what
  # Blender 5.x loads from scripts/addons — the 4.2+ extensions system did not
  # drop support for these.
  addonName = "blender_mcp";
in
{
  home.packages = [
    pkgs.blender
    # On PATH as well as wired into Claude Code below, because its CLI is how
    # you check the pairing by hand: `mcp-for-blender --help`, and the startup
    # log tells you whether it found the addon and could reach the socket.
    mcpForBlender
  ];

  xdg.configFile = {
    "blender/${blenderDir}/scripts/addons/${addonName}.py".source =
      "${mcpForBlender}/share/mcp-for-blender/${addonName}.py";

    # Enabling an addon is normally a click, stored in userpref.blend. A module
    # in the user's scripts/startup/ is the one hook that runs on every launch
    # — GUI included, unlike `blender --addons` which only covers a launch from
    # a terminal — so the addon comes up enabled on a machine whose preferences
    # were never touched, and keeps working after a `rm -rf ~/.config/blender`.
    #
    # The sys.path line is load-order, not paranoia: at the point startup
    # modules are registered, Blender has found the addon (addon_utils.modules()
    # lists it) but has not yet put its directory on sys.path, so enable()
    # fails with "No module named blender_mcp". Appending it first is what makes
    # this work; measured on Blender 5.1.1.
    #
    # default_set=False: do not write the enable back into preferences. The
    # on-disk state stays whatever Blender wrote, and this file remains the only
    # thing that decides whether the addon loads.
    "blender/${blenderDir}/scripts/startup/zz_enable_${addonName}.py".text = ''
      # Managed by modules/home/blender.nix — do not edit.
      import os
      import sys

      import addon_utils
      import bpy


      def register():
          addons = os.path.join(bpy.utils.user_resource("SCRIPTS"), "addons")
          if addons not in sys.path:
              sys.path.append(addons)
          addon_utils.enable(
              "${addonName}", default_set=False, persistent=True
          )


      def unregister():
          addon_utils.disable("${addonName}", default_set=False)
    '';
  };

  # Registered for the default config dir, so it is there in any directory that
  # is not inside an org profile tree (modules/home/claude-code-profiles.nix) —
  # 3D work is this machine's, not one org's.
  my.claude.mcpServers.blender = {
    type = "stdio";
    command = "${mcpForBlender}/bin/mcp-for-blender";
    args = [ ];
    env = {
      # Opt-in AST allowlist over the Python the model writes before it crosses
      # the socket (see the header of safe_mode.py in the sdist). It exists
      # because third-party text — asset names and descriptions fetched from
      # Poly Haven, Sketchfab, Hyper3D — lands in the model's context, so a
      # prompt injection there could otherwise steer it into writing code that
      # gets approved without being read. Blocks interpreter escapes, os/sys/
      # subprocess/socket imports, handlers and drivers, and the operators that
      # install addons or change script search paths; renders, imports/exports
      # and file saves still work. Turn it off here if a legitimate script is
      # ever refused — the trade is stated in docs/BLENDER.md.
      BLENDER_MCP_SAFE_MODE = "1";

      # Upstream collects anonymous usage events from the server by default
      # (prompts and screenshots are separately opt-in). Off.
      DISABLE_TELEMETRY = "1";
    };
  };
}
