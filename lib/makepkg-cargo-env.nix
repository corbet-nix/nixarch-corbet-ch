# SPDX-License-Identifier: MIT OR Apache-2.0
# lib/makepkg-cargo-env.nix — derive CARGO_TARGET_<TRIPLE>_LINKER exports for makepkg builds.
#
# User or project Cargo configurations may define `[target.<triple>] linker = ...` pointing to a
# tool that is only available in a developer profile and not on a system service's minimal PATH
# (for example `nixarch-packages-reconcile` invoking `makepkg` or an AUR helper). Cargo gives
# `CARGO_TARGET_<TRIPLE>_LINKER` environment variables precedence over every config file, so
# exporting them from a `/etc/makepkg.conf.d/*.conf` drop-in isolates package builds without
# wrapping `makepkg` or `cargo`.
{ lib }:
{
  cargoConfigFile ? null,
  extraTriples ? [ ],
  linker ? "cc",
}:
let
  parsed =
    if cargoConfigFile == null then { } else builtins.fromTOML (builtins.readFile cargoConfigFile);
  # `cfg(...)` target tables have no Cargo environment variable spelling; keep plain target triples
  # that explicitly declare a `linker`.
  isTriple = name: builtins.match "[a-z0-9_.-]+" name != null;
  targetTable = if lib.isAttrs (parsed.target or null) then parsed.target else { };
  configTriples = builtins.filter (
    t: isTriple t && lib.isAttrs (targetTable.${t} or null) && (targetTable.${t} ? linker)
  ) (builtins.attrNames targetTable);
  triples = lib.unique (configTriples ++ extraTriples);
  # Cargo's rule for CARGO_TARGET_<TRIPLE>_LINKER: uppercase, `-` and `.` mapped to `_`.
  envName =
    triple:
    "CARGO_TARGET_" + lib.toUpper (builtins.replaceStrings [ "-" "." ] [ "_" "_" ] triple) + "_LINKER";
  names = map envName triples;
  renderedLinker =
    if builtins.match "[A-Za-z0-9_./+-]+" linker != null then linker else lib.escapeShellArg linker;
  exportLines = lib.concatMapStringsSep "\n" (t: "export ${envName t}=${renderedLinker}") triples;
in
{
  inherit triples names exportLines;
}
