# nixarch

`nixarch` makes an Arch-family (Arch or CachyOS) machine manageable from Nix. It
exports `system-manager` modules that converge the installed pacman/AUR package
set to a declared list and add the Arch-specific system plumbing those modules
need, a Home Manager module class for the user layer, and a NixOS class for the
two modules that carry over unchanged. It does not replace the distribution: the
running system remains Arch/CachyOS, and pacman remains the package manager.

The flake is an early scaffold (`pre-alpha`). Modules and helpers are exported
as described below.

## Flake outputs

| Output | Names | Purpose |
|---|---|---|
| `lib` | `makepkgCargoEnv` | Pure helper deriving `CARGO_TARGET_<TRIPLE>_LINKER` exports from Cargo TOML configs and triple lists. |
| `systemManagerModules` | `gshadow-sync`, `device-gids`, `packages`, `packages-audit`, `safety-upgrade`, `base-packages`, `foreign-service`, `logrotate`, `pacman-cache`, `pacman-repos`, `makepkg-cargo`, `client-path`, `gcroot-guard`, `desktop-backend`, `audio-backend`, `shelly`, `cachyos-tools`, `cachyos-settings` | Modules for a `system-manager` configuration. |
| `nixosModules` | `gshadow-sync`, `device-gids`, `default` (`gshadow-sync`) | The same modules for NixOS, where the underlying mechanisms are identical. |
| `homeManagerModules` | `shell`, `dev`, `desktop`, `audio` | Modules for a Home Manager configuration. |
| `packages.x86_64-linux.pacutils-build` | `pkgs/pacutils/` | The build of the pacutils repair package for CachyOS Pacman 7.1 in an isolated Arch container through a BuildKit daemon you provide; see [`pkgs/pacutils/README.md`](pkgs/pacutils/README.md). |
| `checks.<system>.eval-checks` | one derivation per system | Evaluation-time regression checks; see [Checks and tests](#checks-and-tests). |
| `checks.x86_64-linux.pacutils-recipe` | one derivation | The pacutils recipe's checksums match its files and its build script is shellcheck-clean. |
| `formatter.<system>` | `nixfmt-rfc-style` | Formatter for `x86_64-linux` and `aarch64-linux`. |

`device-gids` is exported as a module function with `probeFact` from the
`nixhost` input closed over, so consumers import it like any other module and do
not need to know about that input.

## Usage

Add nixarch as a flake input and import the modules you want. The
`systemManagerModules` class targets `system-manager`; `nixosModules` targets a
NixOS configuration; `homeManagerModules` targets Home Manager.

### system-manager

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixarch.url = "github:corbet-nix/nixarch-corbet-ch";
    nixarch.inputs.nixpkgs.follows = "nixpkgs";
    system-manager.url = "github:numtide/system-manager";
    system-manager.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixarch, system-manager, ... }: {
    systemConfigs.example = system-manager.lib.makeSystemConfig {
      modules = [
        nixarch.systemManagerModules.packages
        nixarch.systemManagerModules.base-packages
        nixarch.systemManagerModules.gshadow-sync
        nixarch.systemManagerModules.device-gids

        {
          nixarch.packages = {
            enable = true;
            pacman = [ "git" "vim" "tmux" ];
            aur = [ "some-aur-package" ];
            aurUser = "builder";
          };

          nixarch.gshadowSync.enable = true;

          nixarch.deviceGidsEnable = true;
          nixarch.deviceGids = {
            render = 500;
            video = 501;
            input = 502;
            tty = 503;
          };
        }
      ];
    };
  };
}
```

An AUR helper (default `paru`) must already be installed and `aurUser` must be a
non-root account with passwordless sudo for that helper. `nixarch` does not
bootstrap either.

### Home Manager

```nix
{
  imports = [
    inputs.nixarch.homeManagerModules.shell
    inputs.nixarch.homeManagerModules.dev
  ];

  nixarch.home.shell.enable = true;
  nixarch.home.dev = {
    enable = true;
    git.userName = "Your Name";
    git.userEmail = "you@example.org";
  };
}
```

### NixOS

`gshadow-sync` and `device-gids` are also available under `nixosModules`; both
solve the same `userborn` and device-group problems there. Import them from
`inputs.nixarch.nixosModules.<name>`; the option names are unchanged.

## Options

Every option below is declared in this repository. `bool` options created with
`mkEnableOption` default to `false`.

### `nixarch.packages`

The package reconciler. `enable` gates the reconcile unit; the list options are
plain lists, so definitions from several modules concatenate.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.packages.enable` | bool | `false` | Enable the reconcile service. |
| `nixarch.packages.pacman` | list of string | `[]` | Official-repo packages installed with `pacman -S --needed`. |
| `nixarch.packages.aur` | list of string | `[]` | AUR packages installed through `aurHelper` as `aurUser`. |
| `nixarch.packages.assumeInstalled` | list of string | `[]` | `name=version` virtual dependency overrides passed as `--assume-installed` to both transactions. |
| `nixarch.packages.syncDbPolicy` | one of `"require-fresh"`, `"upgrade-on-demand"`, `"full-upgrade"`, `"ignore"` | `"require-fresh"` | What the reconciler may do about the age of pacman's sync databases. |
| `nixarch.packages.syncDbMaxAge` | positive integer (seconds) | `172800` | Maximum newest sync-database age before `require-fresh` refuses to install a missing package. |
| `nixarch.packages.aurHelper` | string | `"paru"` | AUR helper binary; it must already exist on the host. |
| `nixarch.packages.aurUser` | null or string | `null` | Non-root user the AUR helper runs as; `null` skips the AUR step with a warning. |
| `nixarch.packages.pruneUndeclared` | bool | `false` | Remove explicitly installed packages not in `pacman`, `aur` or `keep`. |
| `nixarch.packages.pruneOrphans` | bool | `false` | Remove dependency-installed orphans (`pacman -Qdtq`) that the keep floor does not cover. |
| `nixarch.packages.orphanSweepMaxRounds` | positive integer | `5` | Safety cap on the orphan-sweep loop. |
| `nixarch.packages.distro` | `"arch"` or `"cachyos"` | `"arch"` | Selects the derivative-specific package-manager floor that pruning may never remove. |
| `nixarch.packages.extraCriticalKeep` | list of string | `[]` | Additional package-manager preconditions unioned into the non-overridable floor. |
| `nixarch.packages.keep` | list of string | `["base" "base-devel"]` | Groups or names never pruned; setting it replaces the default. |
| `nixarch.packages.effectiveKeep` | list of string, read-only | computed | The keep set actually applied: `keep` plus the package-manager floor. |
| `nixarch.packages.reconcileScript` | package, read-only | computed | The generated reconcile script; exposed for the check suite, not a stable interface. |

### `nixarch.packages.audit`

A timer-driven report of installed-but-undeclared packages and commands that
exist in more than one prefix. It installs, removes and fails nothing. A declared
entry with a version constraint (`nodejs>=26.10.0-2`) counts as declared under its
bare package name.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.packages.audit.enable` | bool | `false` | Enable the periodic audit service and timer. |
| `nixarch.packages.audit.script` | package, read-only, internal | computed | The generated audit script, exposed for static checks. |

### `nixarch.safetyUpgrade`

Periodic unattended full upgrade of the host: when the last completed full upgrade
(the newer of this unit's own recorded success and the newest completed full upgrade
in the pacman log) is at least `minAgeHours` old, it snapshots a ZFS root first
(aborting before the upgrade if that fails), runs `pacman -Syu`, then — only when
`aurUser` is set — the AUR helper as that user, with the same `--assume-installed`
overrides. It never reboots and never runs while pacman holds its lock. Metrics are
Prometheus node_exporter textfile format, written atomically; `textfileDir = null`
disables them.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.safetyUpgrade.enable` | bool | `false` | Enable the timer-driven full-upgrade service and timer. |
| `nixarch.safetyUpgrade.minAgeHours` | positive integer | `20` | Minimum age (hours) of the last full upgrade before this runs again. |
| `nixarch.safetyUpgrade.keepSnapshots` | positive integer | `3` | Pre-upgrade ZFS snapshots of ours that stay. |
| `nixarch.safetyUpgrade.aurUser` | null or string | `null` | User the AUR helper runs as; `null` upgrades official repositories only. |
| `nixarch.safetyUpgrade.aurHelper` | string | `"paru"` | AUR helper binary; it must already exist on the host. |
| `nixarch.safetyUpgrade.assumeInstalled` | list of string | `config.nixarch.packages.assumeInstalled or []` | `name=version` virtual dependency overrides passed to both upgrades. |
| `nixarch.safetyUpgrade.pacmanLog` | string | `"/var/log/pacman.log"` | Pacman log scanned for the last completed full upgrade. |
| `nixarch.safetyUpgrade.stateFile` | string | `"/var/lib/nixarch-safety-upgrade/last-success"` | File recording this unit's last successful upgrade epoch. |
| `nixarch.safetyUpgrade.textfileDir` | null or string | `"/var/lib/node-exporter-textfile"` | Directory for textfile metrics; `null` disables them. |
| `nixarch.safetyUpgrade.textfileName` | string | `"arch-upgrade.prom"` | Textfile metrics file name inside `textfileDir`. |
| `nixarch.safetyUpgrade.lastUpgradeMetric` | string | `"nixarch_last_full_upgrade_timestamp_seconds"` | Gauge for the last completed full-upgrade epoch. |
| `nixarch.safetyUpgrade.lastResultMetric` | string | `"nixarch_safety_upgrade_last_result"` | Gauge for the last run's result (1 ok, 0 failed). |
| `nixarch.safetyUpgrade.unitName` | string | `"nixarch-safety-upgrade"` | Base name of the service and timer units. |
| `nixarch.safetyUpgrade.onCalendar` | string | `"*-*-* 05:40:00"` | Timer calendar event for the daily check. |
| `nixarch.safetyUpgrade.randomizedDelaySec` | string | `"1h"` | Randomised delay added to the timer event. |
| `nixarch.safetyUpgrade.timeoutStartSec` | string | `"3h"` | Maximum duration of one upgrade run. |
| `nixarch.safetyUpgrade.script` | package, read-only, internal | computed | The generated upgrade script, exposed for static checks. |

### `modules/base-packages.nix`

This module has no options of its own. Importing it contributes `reflector`,
`rebuild-detector`, `arch-install-scripts`, `base` and `base-devel` to
`nixarch.packages.pacman`; on `nixarch.packages.distro = "cachyos"` it also adds
the CachyOS keyring, mirrorlists, rate-mirrors tool and hooks, and places `paru`
in `pacman` rather than `aur`.

### `nixarch.deviceGidsEnable`, `nixarch.deviceGids`, `nixarch.ttyDevpts`

Pins named groups to chosen gids, migrates existing groups with `groupmod`, and
optionally remounts `/dev/pts` when the `tty` group is pinned.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.deviceGidsEnable` | bool | `false` | Enable the gid declaration, migration unit and optional devpts unit. |
| `nixarch.deviceGids` | attribute set of integer | `{}` | Group name to gid map; an empty map is a no-op. Per-key defaults are taken from `config.nixiam.posix.deviceGroups` when nixiam is composed in the same evaluation. |
| `nixarch.ttyDevpts.mode` | string | `"620"` | Mode applied when `/dev/pts` is remounted. |
| `nixarch.ttyDevpts.ptmxmode` | string | `"666"` | `ptmxmode` applied when `/dev/pts` is remounted. |
| `nixarch.ttyDevpts.containerEarlyFix.enable` | bool | `false` | Early sysinit, container-only devpts remount and `/dev/ptmx` symlink, before sshd and the user sessions. |
| `nixarch.ttyDevpts.containerEarlyFix.unitName` | string | `"nixarch-container-ptmx"` | Name of the early fix oneshot unit. |
| `nixarch.ttyDevpts.containerEarlyFix.fallbackTtyGid` | integer | `5` | Gid for the early remount when `nixarch.deviceGids.tty` is unset. |

### `nixarch.gshadowSync`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.gshadowSync.enable` | bool | `false` | Install the `gshadow-sync` oneshot that runs `grpconv` when `/etc/gshadow` disagrees with `/etc/group`. |

### `nixarch.foreignServices`

Declarative configuration for services whose binary and systemd unit belong to
pacman. Each attribute name produces one `environment.etc` entry per file and
one bridge oneshot that re-applies the configuration when its content changes.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.foreignServices` | attribute set of submodule | `{}` | Per-service configuration; an empty set is a no-op. |

Submodule options:

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.foreignServices.<name>.configFiles` | attribute set of (path or string) | `{}` | Destination under `/etc` to content; a string becomes `text`, a path becomes `source`, always with `replaceExisting = true`. |
| `nixarch.foreignServices.<name>.restartUnits` | list of string | `[]` | Pacman-owned units restarted when any `configFiles` entry changes. |
| `nixarch.foreignServices.<name>.reapply` | null or string | `null` | Shell command run after the restarts when any `configFiles` entry changes. |

### `nixarch.gcrootGuard`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.gcrootGuard.enable` | bool | `false` | Install the generation-root check unit and the `nixarch-register` wrapper. |
| `nixarch.gcrootGuard.failLoudly` | bool | `true` | Mark the unit failed when the running generation is not a GC root; `false` only logs. |

### `nixarch.desktopBackend`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.desktopBackend.enable` | bool | `false` | Resolve `nixdesktop.want` into `nixarch.packages.pacman` and `nixarch.packages.aur`. |
| `nixarch.desktopBackend.extraPacman` | list of string | `[]` | Host-specific package names appended to the resolved desktop set; AUR-only names are routed to the AUR list. |

### `nixarch.audioBackend`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.audioBackend.enable` | bool | `false` | Resolve `nixaudio.want` into pacman/AUR package names and, when NixAudio's fabric is enabled, set the ABI-matched Nix `pw-jack` transport command. |

### `nixarch.shelly`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.shelly.enable` | bool | `false` | Add the `shelly` graphical package manager to `nixarch.packages.pacman`. |

### `nixarch.cachyosTools`

Four independent, distro-gated CachyOS applications. Each adds its package to
`nixarch.packages.pacman` only when `nixarch.packages.distro = "cachyos"`; an
enabled option on another distro raises an assertion.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.cachyosTools.cachyUpdate.enable` | bool | `false` | Add `cachy-update`. |
| `nixarch.cachyosTools.cachyosHello.enable` | bool | `false` | Add `cachyos-hello`. |
| `nixarch.cachyosTools.cachyosKernelManager.enable` | bool | `false` | Add `cachyos-kernel-manager`. |
| `nixarch.cachyosTools.cachyosPackageinstaller.enable` | bool | `false` | Add `cachyos-packageinstaller`. |

### `nixarch.cachyosSettings`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.cachyosSettings.enable` | bool | `false` | Add `cachyos-settings`, CachyOS's system tuning profile; asserted to require `distro = "cachyos"`. |

### `nixarch.logrotate`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.logrotate.enable` | bool | `false` | Add `logrotate` to `nixarch.packages.pacman` and install a oneshot that enables `logrotate.timer` after the package reconciler. |
| `nixarch.logrotate.dropins` | attribute set of (path or string) | `{}` | Drop-in name to content, installed at `/etc/logrotate.d/<name>`; a string becomes `text`, a path becomes `source`, always with `replaceExisting = true`. |
| `nixarch.logrotate.enableTimerScript` | package, read-only | computed | The generated timer-enable script, exposed for static checks. |

### `nixarch.pacmanCache`

Routes `/etc/pacman.d/*mirrorlist` through an HTTP caching proxy (with
fallback mirrors after the proxy), masks mirror-ranking timers that would
overwrite them, and optionally installs a `PostTransaction` ALPM hook running
`paccache` while adding `"pacman-contrib"` to `nixarch.packages.pacman`.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.pacmanCache.enable` | bool | `false` | Enable proxy mirrorlists and optional cache pruning. |
| `nixarch.pacmanCache.proxyUrl` | string | `""` | Base URL of the HTTP caching proxy; a trailing `/` is stripped. Asserted non-empty when enabled. |
| `nixarch.pacmanCache.mirrorlists` | attribute set of submodule | per-key `mkDefault` from `distro` | Map of `/etc/pacman.d/<name>` entries; `"arch"` populates `mirrorlist`, `"cachyos"` adds `cachyos-mirrorlist` and `cachyos-v3-mirrorlist`. |
| `nixarch.pacmanCache.mirrorlists.<name>.proxyPath` | string | — | Path appended to `proxyUrl` for the primary `Server =` line. |
| `nixarch.pacmanCache.mirrorlists.<name>.fallbackServers` | list of string | `[]` | Fallback `Server =` URLs appended after the proxy line. |
| `nixarch.pacmanCache.pruneLocalCache.enable` | bool | `false` | Install the ALPM hook and add `"pacman-contrib"` to `nixarch.packages.pacman`. |
| `nixarch.pacmanCache.pruneLocalCache.keepVersions` | unsigned integer | `0` | Number of package versions retained by `/usr/bin/paccache -rk<keepVersions>`. |
| `nixarch.pacmanCache.pruneLocalCache.hookName` | string | `"90-paccache.hook"` | Filename of the ALPM hook under `/etc/pacman.d/hooks/`. |
| `nixarch.pacmanCache.maskedTimers` | list of string | `["cachyos-rate-mirrors.timer"]` on `cachyos`, else `[]` | Timer units passed to `systemd.maskedUnits` when enabled and non-empty. |

### `nixarch.pacmanRepos`

Declaratively manages `/etc/pacman.conf` (with `replaceExisting = true` and
mode `0644`) and appends custom repository sections after the base repositories
so official and derivative repositories win package-name collisions. Signed
repositories install their public key into `/etc/pacman.d/<name>.asc` (mode
`0444`, stored in `text`) and create a oneshot key import/local-signing unit
plus an optional isolated single-repository database bootstrap unit ordered
before `nixarch-packages-reconcile.service`.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.pacmanRepos.enable` | bool | `false` | Enable `/etc/pacman.conf` rendering and declared custom repositories. |
| `nixarch.pacmanRepos.managePacmanConf` | bool | `true` | Render `/etc/pacman.conf` (`replaceExisting = true`, mode `0644`). |
| `nixarch.pacmanRepos.baseConfText` | lines | generated from `distro` | Base `[options]` and distro repository sections placed before custom repos; consumer-overridable. |
| `nixarch.pacmanRepos.repos` | attribute set of submodule | `{}` | Custom pacman repositories appended after `baseConfText`. |
| `nixarch.pacmanRepos.repos.<name>.server` | string | — | Repository `Server =` URL (asserted non-empty). |
| `nixarch.pacmanRepos.repos.<name>.sigLevel` | string | `"Required"` | Repository `SigLevel =` setting. |
| `nixarch.pacmanRepos.repos.<name>.publicKey` | null or (path or string) | `null` | Armored public key content or Nix path read via `builtins.readFile` into `text`. |
| `nixarch.pacmanRepos.repos.<name>.fingerprint` | null or string | `null` | 40-character uppercase hex fingerprint; asserted non-null iff `publicKey` is non-null. |
| `nixarch.pacmanRepos.repos.<name>.bootstrapDb` | bool | `true` | Generate a oneshot unit fetching this repository database alone via a temporary config. |
| `nixarch.pacmanRepos.repos.<name>.keyServiceName` | string | `"${name}-key"` | Systemd unit name (without `.service`) for the key import/local-sign unit. |
| `nixarch.pacmanRepos.repos.<name>.dbServiceName` | string | `"${name}-db"` | Systemd unit name (without `.service`) for the database bootstrap unit. |

### `nixarch.makepkgCargo`

Isolates `makepkg` Cargo builds from user or project Cargo config linker
overrides (`[target.<triple>] linker = ...`) by writing an
`/etc/makepkg.conf.d/*.conf` drop-in that exports
`CARGO_TARGET_<TRIPLE>_LINKER=<linker>`, using Cargo's environment variable
precedence rather than wrapping `makepkg` or `cargo`. Backed by
`lib.makepkgCargoEnv { cargoConfigFile ? null, extraTriples ? [], linker ? "cc" }`.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.makepkgCargo.enable` | bool | `false` | Write the `/etc/makepkg.conf.d/<dropInName>` drop-in (asserts at least one resolved triple). |
| `nixarch.makepkgCargo.dropInName` | string | `"90-nixarch-cargo.conf"` | Drop-in filename under `/etc/makepkg.conf.d/`. |
| `nixarch.makepkgCargo.cargoConfigFile` | null or path | `null` | Optional Cargo TOML config whose plain `[target.<triple>]` tables defining `linker` are exported (`cfg(...)` and linker-less tables are ignored). |
| `nixarch.makepkgCargo.triples` | list of string | `[]` | Explicit target triples pinned in addition to any discovered from `cargoConfigFile`. |
| `nixarch.makepkgCargo.linker` | string | `"cc"` | Linker command exported for each resolved `CARGO_TARGET_<TRIPLE>_LINKER` variable. |

### `nixarch.clientPath`

Puts the system-manager bin directory ahead of `/usr/bin` for ordinary
(non-login) zsh and fish shells, using the distros' own drop-in points: zsh
reads `/etc/zsh/zshenv` on every invocation and fish reads
`/etc/fish/conf.d/*.fish`. Login shells are already covered by
`/etc/profile.d`. The zsh file dedupes the directory out of `PATH` before
prepending it, so a login shell that already carries it does not end up with
two copies; the fish drop-in uses `fish_add_path --path --move --prepend`, which
promotes an existing late entry instead of duplicating it and never writes a
universal variable.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.clientPath.enable` | bool | `false` | Render the shell drop-ins. |
| `nixarch.clientPath.binDir` | string | `"/run/system-manager/sw/bin"` | Directory placed at the front of `PATH`. |
| `nixarch.clientPath.zsh.enable` | bool | `true` | Render `/etc/zsh/zshenv` (`replaceExisting = true`). |
| `nixarch.clientPath.fish.enable` | bool | `true` | Render the fish drop-in. |
| `nixarch.clientPath.fish.dropInName` | string | `"10-system-manager-path.fish"` | Drop-in filename under `/etc/fish/conf.d/`. |

### `nixarch.home.shell`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.home.shell.enable` | bool | `false` | Enable fish, starship, zoxide and fzf through Home Manager. |

### `nixarch.home.dev`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.home.dev.enable` | bool | `false` | Enable the git configuration and direnv/nix-direnv. |
| `nixarch.home.dev.git.userName` | null or string | `null` | Git user name written when set. |
| `nixarch.home.dev.git.userEmail` | null or string | `null` | Git user email written when set. |

### `nixarch.home.desktop`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.home.desktop.enable` | bool | `false` | Set nixdesktop's session polkit-agent and keyring options from Arch role names. |
| `nixarch.home.desktop.polkitAgent` | null or one of `"soteria"`, `"polkit-kde-agent"`, `"lxqt-policykit"` | `null` | Polkit agent role; must match the system layer. |
| `nixarch.home.desktop.keyring` | null or one of `"gnome-keyring"`, `"kwallet"`, `"oo7"` | `null` | Secret-service provider role; `oo7` selects the provider without rendering a second daemon unit. |

### `nixarch.home.audio`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixarch.home.audio.enable` | bool | `false` | Set NixAudio's daemon and guard tool paths to `/usr/bin` and, when the fabric is enabled, supply the transport command. |

## Integration with sibling repositories

- **nixhost** is the only family repository this flake takes as an input. Its
  `lib.probeFact` is used by `device-gids` to read
  `config.nixiam.posix.deviceGroups` without confusing "nixiam is absent" with
  "nixiam is present but the value is broken".
- **nixdesktop** is not a flake input. When nixdesktop's profile is imported
  into the same evaluation, `desktop-backend` reads the `nixdesktop.want`
  attribute and resolves it; `homeManagerModules.desktop` writes nixdesktop's
  `session.polkitAgent` and `session.keyring` options.
- **nixaudio** is not a flake input. When its system-manager module is imported
  into the same evaluation, `audio-backend` reads `nixaudio.want` and sets
  `nixaudio.fabric.transport.command`; `homeManagerModules.audio` sets
  `nixaudio.daemon.toolPath` and `nixaudio.guard.toolPath`.
- **nixiam** is not a flake input. `device-gids` reads its
  `nixiam.posix.deviceGroups` option defensively and uses it as the per-key
  default for `nixarch.deviceGids`.
- Domain modules in the wider family publish package names into
  `nixarch.packages.pacman` and `nixarch.packages.aur` from their own
  evaluations; those options are plain lists and concatenate across modules.
- No sibling repository currently lists nixarch as a flake input.

The desktop and audio backends couple by option value, not by dependency edge:
each reads an option the sibling's module declares, so no flake relationship is
needed in either direction.

## Checks and tests

The checks are evaluation-time only. Each check builds a `lib.evalModules` tree
around the module under test with a stubbed system-manager or Home Manager
surface, then inspects the rendered configuration: units, package lists, gid
maps, `/etc` entries and generated script text. Nothing is built, booted or run
against a live machine.

`checks/default.nix` defines these sections:

| Section | What it verifies |
|---|---|
| `packages` | Declared `pacman`/`aur` lists round-trip and concatenate; pruning defaults off and the two prune toggles are independent; `effectiveKeep` always contains the package-manager floor; the reconcile unit exists only when enabled and carries the host PATH; the generated script uses an `if`-guarded AUR batch with per-package fallback and non-zero exit on failure; every `syncDbPolicy` variant renders the expected gate and never a bare `pacman -Sy`. |
| `packages-audit` | The audit service and timer exist only when enabled; the timer is not wanted by the activation target; the service has a finite timeout; group membership is read with one batched `pacman -Sgg` query; a declared entry with a version constraint is compared by its name part. |
| `base-packages` | The uniform package names are always present; `paru` is AUR on `arch` and pacman on `cachyos`, never both; CachyOS repository names appear only on the `cachyos` floor; the lists concatenate with a consumer's own. |
| `device-gids` | A gid map renders into `users.groups`; the `tty` entry arms the devpts unit; an empty map or a disabled module is inert; nixiam's device groups become per-key defaults and a partial override keeps the untouched siblings; the container early fix is off by default, renders a container-gated sysinit unit (fallback gid when `tty` is unpinned, the pinned gid otherwise), honours a custom unit name, and cannot bypass a disabled module. |
| `gshadow-sync` | The unit exists, is ordered after `userborn`/`gid-migrate` and before `shadow.service`, is wanted by both `multi-user.target` and `shadow.service`, and is not `RemainAfterExit`. |
| `desktop-backend` | nixdesktop roles resolve to the expected Arch packages; KDE packages are absent by default and appear on explicit opt-in; capability roles and AUR partitioning behave as declared; the system and user layers agree on the Soteria command. Runs only in the standalone suite. |
| `home-desktop` | The polkit agent renders a unit; `gnome-keyring` renders a keyring unit; `oo7` renders none while remaining the selected provider and raising no assertions. Runs only in the standalone suite. |
| `audio-backend`, `home-audio` | `nixaudio.want` resolves to the expected Arch package floor; SOF firmware is hardware-gated; the ABI-matched Nix `pw-jack` transport command is set on both planes; the Home Manager backend owns the `/usr/bin` tool paths. Runs only in the standalone suite. |
| `gcroot-guard` | The unit PATH reaches `nix-store`; `failLoudly` flips the `ExecStart` `-` prefix; disabled ships neither unit nor wrapper; enabled ships the `nixarch-register` wrapper. |
| `shelly` | Off by default; enabling adds exactly `shelly` to `pacman`, nothing to `aur`, and concatenates with a consumer's list. |
| `cachyos-tools` | All four options default off and are independent; each is gated on `distro = "cachyos"` with an assertion on other distros; nothing lands in `aur`; the lists concatenate. |
| `cachyos-settings` | Off by default; enabling on CachyOS adds exactly `cachyos-settings`; other distros emit nothing and fail an assertion. |
| `logrotate` | Off by default; enabling adds exactly `logrotate` and a timer-enable oneshot ordered after the reconciler without a hard `require`; no `/etc` symlink for the timer is rendered; drop-ins render under `logrotate.d/<name>` with `replaceExisting`. |
| `pacman-cache` | Off by default; empty `proxyUrl` fails an assertion when enabled; trailing `/` in `proxyUrl` is stripped; Arch writes `mirrorlist` (proxy first, fallback second) with no CachyOS lists or masked timers; CachyOS adds both CachyOS mirrorlists and masks `cachyos-rate-mirrors.timer`; enabling `pruneLocalCache` adds `pacman-contrib` and writes the `PostTransaction` `paccache -rk<N>` hook; per-key/per-field `mkDefault` preserves defaults on custom or partial mirrorlist overrides. |
| `pacman-repos` | Off by default; renders `/etc/pacman.conf` (0644, `replaceExisting`) with CachyOS repos only on `cachyos` and custom sections after `[multilib]`; installs public keys (string or path via `builtins.readFile`) as `text` (0444); creates key import/local-sign and isolated single-repo DB bootstrap units with host `PATH` and reconcile ordering; unsigned repos with `bootstrapDb = false` create no services; `managePacmanConf = false` and `baseConfText` overrides work; assertions catch missing/invalid fingerprints and bad repo names. |
| `foreign-service` | Empty `foreignServices` is inert; string and path `configFiles` render with `replaceExisting = true`; the reapply oneshot sets `wantedBy`, `Type`, `RemainAfterExit`, host `PATH`, and `restartTriggers` tracking `environment.etc.<dest>.source`; `restartUnits`, `reapply`, and the empty-actions warning branch render as declared. |
| `home-shell` | Off by default; enabling turns on `programs.{fish,starship,zoxide,fzf}` at `mkDefault`, and consumer overrides win without conflict. |
| `home-dev` | Off by default; enabling turns on `programs.git` defaults and `programs.direnv` + `nix-direnv` at `mkDefault`, keeps `userName`/`userEmail` unset until supplied, and lets consumer overrides win. |
| `makepkg-cargo` | Disabled renders no `/etc` entries; enabled without triples or file fails an assertion; `lib.makepkgCargoEnv` keeps plain `[target.<triple>]` entries defining `linker`, ignores `cfg(...)` and linker-less tables, and shell-escapes non-simple linker strings; enabled module writes `/etc/makepkg.conf.d/<dropInName>` with `replaceExisting = true` and honours custom `dropInName`/`linker`. |
| `client-path` | Disabled renders no `/etc` entries; defaults render `/etc/zsh/zshenv` and the fish drop-in with `replaceExisting = true`, both referencing the default `binDir`; the zsh text dedupes before prepending and exports `PATH` after; each shell toggle omits only its own file; a custom `binDir`/`fish.dropInName` propagates. |
| `etc-source` | No module renders an `environment.etc` entry whose `source` is a string outside the Nix store, with a positive control proving the sweep is not vacuous. |
| `safety-upgrade` | Disabled renders nothing; enabled renders the oneshot service and persistent timer; the default `aurUser = null` omits the AUR step while `nixarch.safetyUpgrade.aurUser = "builder"` renders `runuser -u builder -- paru -Sua --noconfirm`; composed with `packages`, the inherited `--assume-installed` occurs exactly twice (pacman and AUR); the script snapshots ZFS before `pacman -Syu`, never runs a bare `pacman -Sy`, honours the pacman lock, derives the last full upgrade from completed log transactions, writes textfile metrics atomically, and `textfileDir = null` disables metrics. |

### Running

`nix flake check` evaluates `checks.<system>.eval-checks` for `x86_64-linux` and
`aarch64-linux`. The flake passes `nixdesktop` and `nixaudio` as `null`, so the
desktop and audio sections are skipped there and the result records what was
skipped.

The full suite is run standalone, resolving sibling checkouts for the skipped
sections:

```console
$ nix-instantiate --eval --strict -A eval-checks.passedCount checks
```

Override the sibling locations with `--arg nixdesktop <path>` or
`--arg nixaudio <path>`; `probeFact` defaults to a sibling `nixhost` checkout.

CI runs through the pinned `ccid` runner: `.forgejo/workflows/ci.yml` hands its
`verify` job to `ccid job-run`, and `.ci/ccid.toml` selects the `native` and
`list` Nix checks and configures `bash .ci/run-cached.sh` as the job command.

## Repository layout

| Path | Purpose |
|---|---|
| `flake.nix` | Flake entry point; exports module classes, checks and formatter. |
| `modules/` | `system-manager` and NixOS modules. |
| `home/` | Home Manager modules. |
| `lib/` | Pure resolution tables for desktop and audio roles, the Cargo linker env helper, and the host PATH helper. |
| `checks/` | Evaluation-time regression suite. |
| `pkgs/pacutils/` | The pacutils repair package for CachyOS Pacman 7.1: PKGBUILD, patches, builder Dockerfile, sandbox test and `build.sh`. |
| `examples/` | Minimal annotated system-manager and Home Manager configurations. |
| `experiments/` | Throwaway evaluation checks; see [`experiments/README.md`](experiments/README.md). |
| `studies/` | Written-up findings; see [`studies/README.md`](studies/README.md). |
| `site/` | Static project page served from `wrangler.toml`. |
| `.ci/`, `.forgejo/` | CI selection and workflow. |

## Related projects

nixarch is one of a family of small `nix*` repositories that each own one
concern of a NixOS/Arch fleet. The closest siblings used by the modules here
are [nixdesktop][nixdesktop] (desktop roles), [nixaudio][nixaudio] (audio
roles), [nixhost][nixhost] (`probeFact`) and nixiam (the cross-host POSIX group
registry). nixarch occupies the non-NixOS, Arch-family side of the same
declarative-machines idea.

[nixdesktop]: https://github.com/corbet-nix/nixdesktop-corbet-ch
[nixaudio]: https://github.com/corbet-nix/nixaudio-corbet-ch
[nixhost]: https://github.com/corbet-nix/nixhost-corbet-ch

## Licence

Outbound licence is `MIT OR Apache-2.0`. See `LICENSE-MIT` and `LICENSE-APACHE`; every source file carries `SPDX-License-Identifier: MIT OR Apache-2.0`.
