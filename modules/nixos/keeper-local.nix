# keeper-local (datadir/infrastructure agents/keeper/nixos/module.nix), as
# zagreus runs it: the upstream module plus one fix it still needs.
#
# TEMP(keeper-chown): the upstream unit's SystemCallFilter removes
# `@privileged`, which includes the chown family, so keeper cannot hand
# /run/keeper/agent.sock to group keeper-clients and restarts every 5 s
# ("chown socket: operation not permitted"). Found by tests/sandbox-switch.nix.
# Adding `@chown` back only lets it chown files it may already chown (its
# own socket, to a group it is in); it grants no capability. Drop this file's
# override once the upstream module allows `@chown` and the input is bumped.
{ inputs, lib, ... }:
{
  imports = [ "${inputs.datadir-infra}/agents/keeper/nixos/module.nix" ];

  # mkAfter: systemd applies the list in order, so it must follow `~@privileged`.
  systemd.services.keeper.serviceConfig.SystemCallFilter = lib.mkAfter [ "@chown" ];
}
