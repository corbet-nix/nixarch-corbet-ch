# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/client-path.nix — put the system-manager bin directory ahead of /usr/bin for
# ordinary (non-login) zsh and fish shells.
#
# WHY DROP-INS INSTEAD OF A PROFILE SCRIPT.
# Login shells get /etc/profile.d/*.sh sourced for them; an `ssh host command`, a
# `systemd` unit's ExecStart through a shell, or any session child that starts a shell
# non-interactively and non-login does not. zsh reads /etc/zsh/zshenv on EVERY
# invocation (login or not), and fish reads /etc/fish/conf.d/*.fish for every shell, so
# those two files are the distro's own hook points for exactly this case.
#
# The bin directory holds what system-manager publishes to the running Arch system
# (the `sw/bin` prefix it manages), and pacman owns /usr/bin. Putting the former first
# means a command installed by system-manager wins over a same-named distro package,
# while everything else keeps its normal order.
#
# WHY `path=(... ${path:#...})` FOR ZSH RATHER THAN A PLAIN PREPEND.
# A login shell has already put the directory on PATH by the time zshenv runs, so a
# plain prepend would leave TWO copies: the new first one and the old late one. The
# `${path:#dir}` array filter removes every existing occurrence first, then the
# literal puts exactly one at the front. Array form keeps every other entry in order.
#
# WHY `fish_add_path --path --move --prepend` FOR FISH.
# `--move` promotes an existing late entry to the front instead of leaving a
# duplicate, and `--path` acts on PATH directly: no universal-variable write, session
# scope only.
{ config, lib, ... }:
let
  cfg = config.nixarch.clientPath;
in
{
  options.nixarch.clientPath = {
    enable = lib.mkEnableOption "putting the system-manager bin directory ahead of `/usr/bin` on non-login zsh and fish shells";

    binDir = lib.mkOption {
      type = lib.types.str;
      default = "/run/system-manager/sw/bin";
      description = "Directory to place at the front of `PATH` for non-login shells.";
    };

    zsh.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Render `/etc/zsh/zshenv` (read by zsh on every invocation, login or not).";
    };

    fish.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Render a `/etc/fish/conf.d/` drop-in.";
    };

    fish.dropInName = lib.mkOption {
      type = lib.types.str;
      default = "10-system-manager-path.fish";
      description = "Filename of the drop-in written under `/etc/fish/conf.d/`.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.etc = lib.mkMerge [
      (lib.mkIf cfg.zsh.enable {
        "zsh/zshenv" = {
          # Replaces a previously deployed file of the same name declaratively on activation,
          # matching the other environment.etc writers in nixarch.
          replaceExisting = true;
          text = ''
            # Managed by nixarch.clientPath: put the system-manager bin directory ahead of
            # /usr/bin. zsh reads this file on every invocation. Array form dedupes and keeps
            # all other entries in order (login shells already carry it, just later).
            path=(${cfg.binDir} ''${path:#${cfg.binDir}})
            export PATH
          '';
        };
      })

      (lib.mkIf cfg.fish.enable {
        "fish/conf.d/${cfg.fish.dropInName}" = {
          replaceExisting = true;
          text = ''
            # Managed by nixarch.clientPath: same ordering fix for fish (--move promotes an
            # existing late entry to front instead of leaving a duplicate). Acts on PATH
            # directly: no universal-variable write, session scope only.
            fish_add_path --path --move --prepend ${cfg.binDir}
          '';
        };
      })
    ];
  };
}
