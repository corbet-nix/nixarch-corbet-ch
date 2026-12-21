# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/makepkg-cargo.nix — isolate makepkg Cargo builds from user Cargo linker overrides.
#
# WHY AN /etc/makepkg.conf.d DROP-IN INSTEAD OF WRAPPING makepkg OR cargo.
# `makepkg` sources `/etc/makepkg.conf.d/*.conf` and exports variables defined there into
# `build()`. Meanwhile, Cargo gives `CARGO_TARGET_<TRIPLE>_LINKER` environment variables
# precedence over all config files, including `~/.cargo/config.toml` and ancestor config files
# under `$HOME` (where AUR helpers often place build directories). Exporting the target linker
# variables in `/etc/makepkg.conf.d/<dropInName>` overrides developer linker settings for every
# target triple configured in `cargoConfigFile` or `triples`, without wrapping `makepkg` or
# `cargo` and without altering other Cargo settings such as mirrors or terminal colors.
#
# WHY `replaceExisting = true`. Matches the other `environment.etc` writers in nixarch so a
# previously deployed drop-in with the same filename is replaced declaratively on activation.
{ config, lib, ... }:
let
  cfg = config.nixarch.makepkgCargo;
  makepkgCargoEnv = import ../lib/makepkg-cargo-env.nix { inherit lib; };
  env = makepkgCargoEnv {
    inherit (cfg) cargoConfigFile linker;
    extraTriples = cfg.triples;
  };
in
{
  options.nixarch.makepkgCargo = {
    enable = lib.mkEnableOption "a makepkg.conf.d drop-in that pins Cargo target linkers for package builds";

    dropInName = lib.mkOption {
      type = lib.types.str;
      default = "90-nixarch-cargo.conf";
      description = "Filename of the drop-in written under `/etc/makepkg.conf.d/`.";
    };

    cargoConfigFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Optional Cargo TOML config file whose `[target.<triple>]` tables defining `linker`
        are extracted into `CARGO_TARGET_<TRIPLE>_LINKER` exports. `cfg(...)` tables and
        targets without a `linker` key are ignored.
      '';
    };

    triples = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "x86_64-unknown-linux-gnu" ];
      description = ''
        Explicit Cargo target triples to pin in addition to any triples discovered from
        `cargoConfigFile`.
      '';
    };

    linker = lib.mkOption {
      type = lib.types.str;
      default = "cc";
      description = "Linker command exported for each resolved `CARGO_TARGET_<TRIPLE>_LINKER` variable.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = env.triples != [ ];
        message = ''
          nixarch.makepkgCargo.enable is true, but no Cargo target triples were resolved.
          Set nixarch.makepkgCargo.cargoConfigFile (with [target.<triple>] linker entries)
          and/or nixarch.makepkgCargo.triples.
        '';
      }
    ];

    environment.etc."makepkg.conf.d/${cfg.dropInName}" = {
      replaceExisting = true;
      text = ''
        #!/hint/bash
        # shellcheck disable=2034
        # Managed by nixarch.makepkgCargo — pin Cargo target linkers for makepkg package
        # builds so user or developer Cargo config linker settings do not leak into builds.
        ${env.exportLines}
      '';
    };
  };
}
