# MCP for Blender — the MCP *server* half of ahujasid/blender-mcp (published to
# PyPI as `mcp-for-blender` since the rename). It speaks MCP stdio to the client
# and a line protocol to a socket the Blender addon opens on localhost:9876.
#
# Packaged here instead of following upstream's `uvx mcp-for-blender`: uvx
# resolves and downloads on FIRST RUN, so which version drives Blender would
# depend on when the uv cache was last filled, and a machine rebuilt from this
# flake would not get the same one. That is exactly what flake.lock exists to
# prevent (AGENTS.md rule 3). Pinned here, the version is a reviewable edit.
#
# Not in nixpkgs as of 26.05, hence pkgs/ — checked with
#   nix eval --raw nixpkgs#mcp-for-blender.version
# before adding to this; drop this directory if it ever lands upstream.
#
# The Blender-side addon ships in the same sdist, so it is installed into
# share/ rather than fetched separately: one source, one version, no way for
# the two halves to drift. modules/home/blender.nix links it into Blender's
# user addons directory.
{
  lib,
  python3Packages,
  fetchPypi,
}:
python3Packages.buildPythonApplication rec {
  pname = "mcp-for-blender";
  version = "2.2.6";
  pyproject = true;

  src = fetchPypi {
    # Underscored: the sdist is mcp_for_blender-<version>.tar.gz.
    pname = "mcp_for_blender";
    inherit version;
    hash = "sha256-C08waAQme+gEzzFXRKpV0BBIXdbZGdS7cnDsP1G279k=";
  };

  build-system = [ python3Packages.setuptools ];

  dependencies = with python3Packages; [
    mcp
    httpx
  ];

  # The addon is a single legacy-style .py (bl_info, Blender 3.0+), which is
  # still what Blender 5.x loads from scripts/addons. `bundled/addon.py` is the
  # copy the project's own `install-addon` command writes out; the top-level
  # addon.py in the sdist is a duplicate of it.
  postInstall = ''
    install -Dm644 src/blender_mcp/bundled/addon.py \
      $out/share/mcp-for-blender/blender_mcp.py
  '';

  # The sdist ships tests/, but they are written against the project's own dev
  # environment (pytest-asyncio, fakes that patch modules by path) and several
  # reach for the network. Importing the server module is the check that
  # actually guards what this derivation is for: that the dependency closure is
  # complete enough for the client to spawn it.
  doCheck = false;

  pythonImportsCheck = [
    "blender_mcp.server"
    "blender_mcp.safe_mode"
  ];

  meta = {
    description = "MCP server that drives Blender over a local socket";
    homepage = "https://github.com/ahujasid/blender-mcp";
    license = lib.licenses.mit;
    mainProgram = "mcp-for-blender";
    platforms = lib.platforms.all;
  };
}
