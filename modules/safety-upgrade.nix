# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/safety-upgrade.nix — periodic unattended full upgrade of an Arch-family host.
#
# Nothing in nixarch.packages keeps the SYSTEM current: the reconciler converges the
# declared package set, but only a full upgrade (pacman -Syu, then the AUR helper over
# the installed set) moves every installed package forward. This module is that upgrade
# path, on a timer, with the safety properties a hand-run upgrade has by habit made
# explicit and checkable:
#
#   - AGE GATE. It runs only when the last completed full upgrade is at least
#     `minAgeHours` old. "Last completed" is the newer of this unit's own recorded
#     success (`stateFile`) and the newest full upgrade in the pacman log whose
#     transaction completed (`log_full` below) — a hand-run upgrade therefore counts,
#     and a start that failed before or inside its transaction never does. Too young
#     is a successful no-op that keeps the previous result metric.
#   - LOCK. While pacman holds its lock (/var/lib/pacman/db.lck) the run exits 0
#     untouched; something else is upgrading right now.
#   - SNAPSHOT BEFORE UPGRADE. On a ZFS root it snapshots the root dataset first and
#     does NOT upgrade when that snapshot fails — no upgrade without a way back. It
#     keeps the newest `keepSnapshots` of its own pre-upgrade snapshots. On a non-ZFS
#     root (or without the zfs tool) it logs that and continues: the rollback there is
#     the host's own, if it has one.
#   - FULL UPGRADE, NEVER PARTIAL. `pacman -Syu --noconfirm`, never a bare `-Sy`, and
#     with the same `--assume-installed` dependency overrides the reconciler passes
#     (see nixarch.packages.assumeInstalled), so an upgrade does not stop on a conflict
#     the reconciler was already told about. The AUR step runs only when `aurUser` is
#     set, as that user via runuser, with the same overrides.
#   - NEVER REBOOTS. A new kernel or driver set waits for the operator's reboot. A
#     failed run records result 0 in the textfile metrics and exits non-zero, so the
#     failed unit is visible rather than silently skipped; systemd retries it
#     on-failure (see the service below).
#
# Metrics are Prometheus node_exporter textfile format, written atomically (a `.new`
# file renamed over the target), and can be disabled entirely with
# `textfileDir = null`. There are no host-specific values in this module: the AUR user,
# helper, paths, metric names and schedule are all options with generic defaults.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.nixarch.safetyUpgrade;

  # The same dependency exceptions the package reconciler passes (see
  # nixarch.packages.assumeInstalled): packaged dependencies that are stricter than the
  # software, which a full upgrade re-resolves and would otherwise stop on. Escaped per
  # entry so a `name=version` string reaches pacman as one argument.
  assume = lib.concatMapStringsSep " " (
    p: "--assume-installed ${lib.escapeShellArg p}"
  ) cfg.assumeInstalled;

  textfileEnabled = cfg.textfileDir != null;
  outPath = if textfileEnabled then "${cfg.textfileDir}/${cfg.textfileName}" else "";

  script = pkgs.writeShellScript cfg.unitName ''
    set -u
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gawk
        pkgs.gnugrep
        pkgs.gnused
        pkgs.util-linux
      ]
    }:/usr/bin:/usr/local/bin
    log=${cfg.pacmanLog}
    state=${cfg.stateFile}
    ${lib.optionalString textfileEnabled ''
      out=${outPath}
      write() { # write <last-full-upgrade-epoch> <result>
        mkdir -p ${cfg.textfileDir}
        printf '# TYPE ${cfg.lastUpgradeMetric} gauge\n${cfg.lastUpgradeMetric} %s\n# TYPE ${cfg.lastResultMetric} gauge\n${cfg.lastResultMetric} %s\n' "$1" "$2" > "$out.new" && mv -f "$out.new" "$out"
      }
    ''}
    ${lib.optionalString (!textfileEnabled) ''
      write() { :; }
    ''}
    log_full() { # epoch of the newest full upgrade in the pacman log that COMPLETED: a
      # "starting full system upgrade" whose transaction reached "[ALPM] transaction
      # completed" before the next "[PACMAN] Running". A start that failed before or
      # inside its transaction never counts, so a failed attempt cannot silence the gate.
      ts=$(awk '/\[PACMAN\] starting full system upgrade/ { cand = $1 } /\[PACMAN\] Running/ && !/starting full system upgrade/ { cand = "" }
                /\[ALPM\] transaction completed/ { if (cand != "") { ok = cand; cand = "" } } END { print ok }' "$log" 2>/dev/null | tr -d '[]')
      if [ -n "$ts" ]; then date -d "$ts" +%s 2>/dev/null || echo 0; else echo 0; fi
    }
    last_full() { # the newer of our own recorded success and the log's last completed
      # full upgrade, 0 when neither exists
      own=$(cat "$state" 2>/dev/null | grep -E '^[0-9]+$' || echo 0)
      lg=$(log_full)
      if [ "$own" -gt "$lg" ]; then echo "$own"; else echo "$lg"; fi
    }
    now=$(date +%s)
    last=$(last_full)
    age_h=$(( (now - last) / 3600 ))
    if [ "$last" -gt 0 ] && [ "$age_h" -lt ${toString cfg.minAgeHours} ]; then
      echo "${cfg.unitName}: last full upgrade $age_h hour(s) ago (< ${toString cfg.minAgeHours}), nothing to do"
      ${lib.optionalString textfileEnabled ''
        write "$last" "$(sed -n 's/^${cfg.lastResultMetric} //p' "$out" 2>/dev/null | tail -n 1 | grep . || echo 1)"
      ''}
      exit 0
    fi
    if [ -e /var/lib/pacman/db.lck ]; then echo "${cfg.unitName}: pacman holds its lock, next run" >&2; exit 0; fi
    echo "${cfg.unitName}: last full upgrade $age_h hour(s) ago (epoch $last), upgrading"
    fail() { echo "${cfg.unitName}: $1" >&2; write "$last" 0; exit 1; }
    if command -v zfs >/dev/null 2>&1 && [ "$(findmnt -no FSTYPE /)" = zfs ]; then
      ds=$(findmnt -no SOURCE /)
      snap="$ds@pre-upgrade-$(date +%Y%m%d-%H%M%S)"
      zfs snapshot "$snap" || fail "the ZFS snapshot $snap failed: no upgrade without a way back"
      echo "${cfg.unitName}: snapshot $snap"
      zfs list -H -t snapshot -o name -s creation -d 1 "$ds" | grep '@pre-upgrade-' | head -n -${toString cfg.keepSnapshots} | while read -r old; do zfs destroy "$old"; done
    else
      echo "${cfg.unitName}: no ZFS root here, no snapshot (the rollback is the host's own)"
    fi
    pacman -Syu --noconfirm ${assume} || fail "pacman -Syu failed"
    ${lib.optionalString (cfg.aurUser != null) ''
      runuser -u ${cfg.aurUser} -- ${cfg.aurHelper} -Sua --noconfirm ${assume} || fail "${cfg.aurHelper} -Sua (AUR) failed"
    ''}
    mkdir -p "$(dirname "$state")" && date +%s > "$state" # success is recorded by us: a run with nothing to download still counts
    write "$(last_full)" 1
    echo "${cfg.unitName}: done (no reboot)"
  '';
in
{
  options.nixarch.safetyUpgrade = {
    enable = lib.mkEnableOption "periodic unattended full upgrade with pre-upgrade ZFS snapshot and optional Prometheus textfile metrics";

    minAgeHours = lib.mkOption {
      type = lib.types.ints.positive;
      default = 20;
      description = "The upgrade runs when the last full upgrade is at least this many hours old (20: once a day, tolerant of the timer's random delay).";
    };

    keepSnapshots = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      description = "Pre-upgrade ZFS snapshots of ours that stay.";
    };

    aurUser = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "The user that runs the AUR helper (which needs passwordless sudo for its internal install step); null = official repositories only. Never hardcoded: a host that wants AUR upgrades names its own user here.";
    };

    aurHelper = lib.mkOption {
      type = lib.types.str;
      default = "paru";
      description = "AUR helper binary run as `aurUser` for the AUR upgrade step. Must already exist on the host.";
    };

    assumeInstalled = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.nixarch.packages.assumeInstalled or [ ];
      defaultText = lib.literalExpression "config.nixarch.packages.assumeInstalled or [ ]";
      description = ''
        Dependencies to satisfy with a virtual package instead of a real one, as
        `name=version` (pacman's `--assume-installed`), passed to BOTH the
        `pacman -Syu` and the AUR-helper upgrade. Inherited from
        `nixarch.packages.assumeInstalled` when the packages module is composed in
        the same evaluation, so the full upgrade does not stop on a conflict the
        reconciler was already told about; set it here to override that inheritance.
      '';
    };

    pacmanLog = lib.mkOption {
      type = lib.types.str;
      default = "/var/log/pacman.log";
      description = "Pacman log scanned for the last completed full upgrade.";
    };

    stateFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/nixarch-safety-upgrade/last-success";
      description = "File recording this unit's last successful full-upgrade epoch. The age gate takes the newer of this and the pacman log.";
    };

    textfileDir = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "/var/lib/node-exporter-textfile";
      description = "Directory for the Prometheus node_exporter textfile metrics; null disables metrics entirely.";
    };

    textfileName = lib.mkOption {
      type = lib.types.str;
      default = "arch-upgrade.prom";
      description = "Textfile metrics file name inside `textfileDir`.";
    };

    lastUpgradeMetric = lib.mkOption {
      type = lib.types.str;
      default = "nixarch_last_full_upgrade_timestamp_seconds";
      description = "Gauge name for the last completed full-upgrade epoch in the textfile metrics.";
    };

    lastResultMetric = lib.mkOption {
      type = lib.types.str;
      default = "nixarch_safety_upgrade_last_result";
      description = "Gauge name for the last run's result (1 ok, 0 failed) in the textfile metrics. A too-young run keeps the previous value, defaulting to 1.";
    };

    unitName = lib.mkOption {
      type = lib.types.str;
      default = "nixarch-safety-upgrade";
      description = "Base name of the service and timer units.";
    };

    onCalendar = lib.mkOption {
      type = lib.types.str;
      default = "*-*-* 05:40:00";
      description = "When the daily check fires (systemd calendar event for the timer).";
    };

    randomizedDelaySec = lib.mkOption {
      type = lib.types.str;
      default = "1h";
      description = "Randomised delay added to the timer's calendar event.";
    };

    timeoutStartSec = lib.mkOption {
      type = lib.types.str;
      default = "3h";
      description = "Maximum time one upgrade run may take before systemd stops it.";
    };

    script = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      internal = true;
      description = "The generated safety-upgrade script, exposed for static regression checks.";
    };
  };

  config = lib.mkIf cfg.enable {
    nixarch.safetyUpgrade.script = script;

    systemd.services.${cfg.unitName} = {
      description = "nixarch: periodic full upgrade when the last one is older than ${toString cfg.minAgeHours} hours";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${script}";
        TimeoutStartSec = cfg.timeoutStartSec;
        Nice = 15;
        IOSchedulingClass = "idle";
        # A failed night (e.g. a mirror timing out on large downloads) is retried an
        # hour apart, not left for the next day: the run is idempotent, because once
        # it succeeded the age gate makes the next run a no-op.
        Restart = "on-failure";
        RestartSec = "1h";
      };
      unitConfig = {
        StartLimitIntervalSec = "4h";
        StartLimitBurst = 3;
      };
    };

    systemd.timers.${cfg.unitName} = {
      description = "nixarch: daily check of the age of the last full upgrade";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.onCalendar;
        Persistent = true;
        RandomizedDelaySec = cfg.randomizedDelaySec;
        Unit = "${cfg.unitName}.service";
      };
    };
  };
}
