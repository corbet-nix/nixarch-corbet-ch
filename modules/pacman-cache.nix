# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/pacman-cache.nix — route pacman mirrorlists through an HTTP caching proxy
# and optionally prune the local package cache after each transaction.
#
# WHY MIRRORLISTS INSTEAD OF pacman.conf. Arch and CachyOS repositories include
# separate mirrorlist files under /etc/pacman.d/:
#   /etc/pacman.d/mirrorlist             [core], [extra], [multilib]  $repo/os/$arch
#   /etc/pacman.d/cachyos-mirrorlist     [cachyos]                    $arch/$repo
#   /etc/pacman.d/cachyos-v3-mirrorlist  [cachyos-*-v3]               $arch_v3/$repo
# Writing those mirrorlists with the proxy `Server =` line first routes every
# repository download through the proxy (such as pacoloco) without replacing
# pacman.conf.
#
# WHY A PUBLIC FALLBACK MIRROR STAYS AFTER THE PROXY. pacman tries `Server =`
# entries in order, so the proxy is always queried first while the fallback mirror
# keeps package installs working when a roaming machine is away from the proxy or
# the proxy is unavailable.
#
# WHY cachyos-rate-mirrors.timer IS MASKED ON CACHYOS. CachyOS enables a timer
# that rewrites the mirrorlists from a speed ranking, which would silently replace
# the proxy lines. Masking the timer stops the schedule without touching the static
# service unit.
#
# WHY LOCAL CACHE PRUNING USES paccache. When an upstream caching proxy already
# holds downloaded packages, a PostTransaction ALPM hook invoking `pacman-contrib`'s
# `paccache -rk<keepVersions>` keeps `/var/cache/pacman/pkg` bounded (including
# zero kept versions when `keepVersions = 0`), while `nixarch.packages.pacman`
# declares `"pacman-contrib"` so the reconciler never prunes the tool the hook
# depends on.
{ config, lib, ... }:
let
  cfg = config.nixarch.pacmanCache;
  distro = config.nixarch.packages.distro or "arch";
  normalizedProxyUrl = lib.removeSuffix "/" cfg.proxyUrl;

  defaultMirrorlists = {
    mirrorlist = {
      proxyPath = "/repo/archlinux/$repo/os/$arch";
      fallbackServers = [ "https://geo.mirror.pkgbuild.com/$repo/os/$arch" ];
    };
  }
  // lib.optionalAttrs (distro == "cachyos") {
    cachyos-mirrorlist = {
      proxyPath = "/repo/cachyos/$arch/$repo";
      fallbackServers = [ "https://at.cachyos.org/repo/$arch/$repo" ];
    };
    cachyos-v3-mirrorlist = {
      proxyPath = "/repo/cachyos/$arch_v3/$repo";
      fallbackServers = [ "https://at.cachyos.org/repo/$arch_v3/$repo" ];
    };
  };

  mkMirrorlistText =
    entry:
    let
      proxyLine = "Server = ${normalizedProxyUrl}/${lib.removePrefix "/" entry.proxyPath}";
      fallbackLines = map (server: "Server = ${server}") entry.fallbackServers;
    in
    lib.concatStringsSep "\n" (
      [
        "# Managed by nixarch.pacmanCache — do not edit."
        proxyLine
      ]
      ++ fallbackLines
    )
    + "\n";

  mirrorlistEtcEntries = lib.mapAttrs' (
    name: entry:
    lib.nameValuePair "pacman.d/${name}" {
      replaceExisting = true;
      text = mkMirrorlistText entry;
    }
  ) cfg.mirrorlists;

  hookEtcEntry = lib.optionalAttrs cfg.pruneLocalCache.enable {
    "pacman.d/hooks/${cfg.pruneLocalCache.hookName}" = {
      replaceExisting = true;
      text = ''
        [Trigger]
        Operation = Install
        Operation = Upgrade
        Type = Package
        Target = *

        [Action]
        Description = Prune local pacman package cache via paccache
        When = PostTransaction
        Exec = /usr/bin/paccache -rk${toString cfg.pruneLocalCache.keepVersions}
      '';
    };
  };
in
{
  options.nixarch.pacmanCache = {
    enable = lib.mkEnableOption "routing pacman mirrorlists through an HTTP caching proxy and optionally pruning the local cache";

    proxyUrl = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "http://arch-cache.example";
      description = ''
        Base URL of the HTTP caching proxy (for example pacoloco). Any single trailing
        `/` is stripped automatically. Must be non-empty when
        `nixarch.pacmanCache.enable` is true.
      '';
    };

    mirrorlists = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            proxyPath = lib.mkOption {
              type = lib.types.str;
              description = "Path appended to `proxyUrl` for the primary `Server =` line (for example `/repo/archlinux/$repo/os/$arch`).";
            };
            fallbackServers = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Fallback `Server =` URLs appended after the proxy line, in order.";
            };
          };
        }
      );
      default = { };
      description = ''
        Map of mirrorlist filename under `/etc/pacman.d/` to its proxy path and fallback
        servers. Defaults are populated per key via `lib.mkDefault` based on
        `nixarch.packages.distro` (`"arch"` gets `mirrorlist`; `"cachyos"` adds
        `cachyos-mirrorlist` and `cachyos-v3-mirrorlist`), so adding a custom entry or
        overriding one field preserves the remaining defaults.
      '';
    };

    pruneLocalCache = {
      enable = lib.mkEnableOption "a PostTransaction ALPM hook that runs paccache to prune /var/cache/pacman/pkg";

      keepVersions = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 0;
        description = "Number of package versions `paccache -rk<keepVersions>` retains in the local cache (`0` removes all downloaded tarballs).";
      };

      hookName = lib.mkOption {
        type = lib.types.str;
        default = "90-paccache.hook";
        description = "Filename of the ALPM hook installed under `/etc/pacman.d/hooks/`.";
      };
    };

    maskedTimers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Systemd timer units masked via `systemd.maskedUnits` when enabled, preventing
        mirror-ranking timers from overwriting the declared mirrorlists. Defaults via
        `lib.mkDefault` to `["cachyos-rate-mirrors.timer"]` when
        `nixarch.packages.distro == "cachyos"`, otherwise `[]`.
      '';
    };
  };

  config = lib.mkMerge [
    {
      nixarch.pacmanCache.mirrorlists = lib.mapAttrs (
        _: v: lib.mapAttrs (_: lib.mkDefault) v
      ) defaultMirrorlists;

      nixarch.pacmanCache.maskedTimers = lib.mkDefault (
        if distro == "cachyos" then [ "cachyos-rate-mirrors.timer" ] else [ ]
      );
    }

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = normalizedProxyUrl != "";
          message = ''
            nixarch.pacmanCache.enable is true but nixarch.pacmanCache.proxyUrl is empty.
            Set nixarch.pacmanCache.proxyUrl to the base URL of your HTTP caching proxy
            (for example "http://arch-cache.example").
          '';
        }
      ];

      environment.etc = mirrorlistEtcEntries // hookEtcEntry;

      nixarch.packages.pacman = lib.mkIf cfg.pruneLocalCache.enable [ "pacman-contrib" ];

      systemd.maskedUnits = lib.mkIf (cfg.maskedTimers != [ ]) cfg.maskedTimers;
    })
  ];
}
