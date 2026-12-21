# checks/

Eval-level regression checks for nixarch's system-manager modules. `nixarch` is the substrate
under two real desktops (see the root README's Vision), so a change here that silently breaks a
module deserves to fail loudly before it ever reaches `system-manager switch`.

## What this is, and isn't

**Is:** every check builds a real `lib.evalModules` tree around the module(s) under test and
inspects what lands in `config` — units, package lists, gid maps. Pure evaluation, no build, no
VM, no store realisation of anything but a trivial pass/fail marker derivation at the end.

**Isn't:** a test that pacman actually converges, that `grpconv` actually heals `/etc/gshadow`, or
that a system-manager generation actually gets rooted. Those are facts about a *running* box, not
about a configuration, and no amount of evaluation can answer them — see the header comments on
`modules/gcroot-guard.nix` for what was instead verified directly against a live CachyOS machine.

**One exception:** `pacutils-recipe` (`checks/pacutils-recipe.nix`, `checks.x86_64-linux.pacutils-recipe`) is a
build, not an evaluation. It belongs to the pacutils repair recipe in `pkgs/pacutils`, which is only exercised by a
container build that needs a BuildKit daemon; the check proves what needs none: every file the `PKGBUILD` names with a
checksum is that file, and the recipe's build script is shellcheck-clean.

## The stub pattern

None of nixarch's modules are NixOS modules with a real option tree to evaluate against — they're
system-manager modules, and only system-manager itself provides `systemd.services`,
`environment.systemPackages`, and `users.groups`. Building a real system-manager evaluation here
would mean adding `numtide/system-manager` as a flake input just to run checks, for a project
whose `flake.nix` deliberately has [one input](../flake.nix) and says so.

Instead, `default.nix` declares the same handful of options as bare, opaque `attrsOf attrs` /
`listOf package` stubs and evaluates the real module against those. This is the exact trick
`experiments/desktop-backend-eval.nix` and `experiments/gcroot-guard-eval.nix` already used ad
hoc; this file is the permanent version, covering every module those two didn't. One consequence
worth knowing if you add a check: because the stub is opaque (not a submodule), a value wrapped in
`lib.mkForce` — `environment.PATH`, most notably — comes back through `config` still wrapped.
`unwrap` undoes that.

`home/desktop.nix` gets the mirror treatment (`homeManagerSurfaceStub`): home-manager's surface,
as far as anything in this pairing touches it, is `systemd.user.services` plus assertions. What is
*not* stubbed there is nixdesktop's own `home/session.nix` — that one is imported for real,
because every property worth asserting about the user layer (which unit gets rendered, with which
process shape) is produced by **its** provider dispatch from the values `home/desktop.nix` hands
it. Stubbing it would only prove that this module writes the options it writes.

`foreignServiceSurfaceStub` gives `environment.etc` a typed submodule (`text`, `source`,
`replaceExisting`, `mode`) so `modules/foreign-service.nix`'s `restartTriggers` cross-reference
into `config.environment.etc.<dest>.source` resolves for both string and path entries without
disturbing the opaque `systemManagerSurfaceStub` used by `logrotate` and `etc-source`.
`homeProgramsSurfaceStub` stubs the `programs.{fish,starship,zoxide,fzf,git,direnv}` options
consumed by `home/shell.nix` and `home/dev.nix`.

## Coverage

- **`packages`** — declared `pacman`/`aur` lists round-trip through the option surface, including
  concatenation across two modules touching the same list; `pruneUndeclared` defaults off (the
  one safety property worth a dedicated check: it runs `pacman -Rns` on a real box, and pacman
  cannot distinguish "genuinely undeclared" from "declared by a list you forgot to write"); the
  reconcile unit exists only when enabled and carries the host-tools PATH override without which
  `pacman`/`runuser` don't resolve at all. The AUR-isolation step (a batch `paru` failure falls
  back to one invocation per package, so a single stale AUR checksum can't take the rest of the
  declared set down with it) gets a static-text pass over the actual generated reconcile script,
  via `pkgs.writeShellScript`'s own `.text` passthru — the module exposes the derivation itself as
  `nixarch.packages.reconcileScript` for exactly this. That proves the SHAPE of the control flow
  (batch attempt `if`-guarded not bare, a reachable per-package fallback loop, a tracked failure
  turning into a non-zero exit) without building or running anything; it does not prove paru
  itself behaves this way on a real box — see "Is/Isn't" above. That side was checked by hand:
  render the script, run it under stubbed `pacman`/`paru`/`runuser` with one package made to fail,
  confirm the others still install and the process exits non-zero.

  The same static-text treatment covers the **sync-database policy** (`syncDbPolicy`), which
  selects between three quite different scripts at eval time. Pinned: the default is
  `"require-fresh"` and never upgrades the host; `"full-upgrade"` really does render
  `pacman -Syu --noconfirm` and announces itself; `"upgrade-on-demand"` renders the same
  upgrade but only inside a `repo_missing` branch computed from the repository list alone (never the
  AUR list), judges groups by their members, aborts when the upgrade fails, and precedes the install;
  both upgrading policies pass the `assumeInstalled` overrides to the upgrade; **no policy renders a bare `pacman -Sy`**, which
  is the partial-upgrade footgun and the reflex fix this module deliberately does not offer; the
  freshness gate is conditional on `pacman -T` reporting something actually missing, and lands
  *before* the install rather than after it (an order, checked with offsets, not just presence);
  the configured `syncDbMaxAge` reaches the generated comparison; and a failed transaction reports
  the database age under every policy, so the mystery 404 stays named. Assertions about what a
  *message* says are scoped to that message via `infixBetween` — these scripts carry their own
  reasoning as comments, and an unscoped `hasInfix` stays green after the operator-facing sentence
  is deleted because the comment above it still says the words. The runtime side was checked the
  same way as the AUR step: render the script, run it under a stubbed `pacman` with a deliberately
  old sync directory, confirm it aborts *before* `pacman -S` on a stale database with something to
  fetch, stays quiet on a stale database with nothing to fetch, and names the database age when a
  stubbed 404 comes back.
- **`packages-audit`** — the drift report is scheduled by a timer and is never wanted by the
  activation target; its service has a finite ten-minute ceiling and does not remain active after
  reporting. Static script checks pin the performance-critical query shape: one `pacman -Sgg`
  reads the complete group-membership index, rather than one `pacman -Sgq` process per declared
  package. This is paired with a live, read-only benchmark on CachyOS: 4,189 membership rows in
  204 ms, with a 283-member group expanded correctly. The previous per-package implementation
  held `system-manager.target` open for 97 minutes and made the activation engine time out after
  30 seconds.
- **`base-packages`** — `reflector`, `rebuild-detector`, `arch-install-scripts`, `base` and
  `base-devel` land in `pacman` regardless of `nixarch.packages.distro` (the same answer on every
  Arch-family host); `paru` is the one name that splits on it — `aur` on the default `"arch"`
  floor (a plain Arch host has no repository that carries a prebuilt one), lifted to `pacman` only
  on `distro = "cachyos"`, and never present in both lists at once on either setting. Also proves
  the list concatenates with a consumer's own `pacman`/`aur` entries, the same property
  `desktop-backend`/`shelly`/`logrotate` are each checked for.
- **`device-gids`** — a gid map renders into `users.groups.<name>.gid`; the `tty` entry alone
  arms the devpts remount unit; an empty map, and a populated map with the module disabled, are
  both genuine no-ops (no unit, no group declarations). `nixarch.ttyDevpts.containerEarlyFix`
  emits nothing by default; enabled, it renders a `sysinit.target` oneshot gated on
  `ConditionVirtualization = "container"`, carrying the pinned tty gid (or `fallbackTtyGid` when
  none is pinned) and the `ln -sf pts/ptmx /dev/ptmx` step, honours a custom `unitName`, and is
  still suppressed when the module itself is disabled.
- **`gshadow-sync`** — enabling the module produces the `gshadow-sync` unit with its documented
  ordering (`after` userborn/gid-migrate, `before` shadow.service, `wantedBy` both
  multi-user.target and shadow.service) and is *not* `RemainAfterExit`; disabled contributes
  nothing.
- **`desktop-backend`** — nixdesktop's shared roles resolve to real Arch packages (file manager,
  polkit agent, capabilities), while the selected compositor remains owned by its integration
  product, and — the regression this suite most wants to catch — the
  **defaults pull in zero KDE packages**. The old profile defaulted the polkit agent to
  `polkit-kde-agent`, so an unopinionated consumer silently got a KDE Frameworks stack reinstalled
  on every activation. A positive-control check proves `polkit-kde-agent`/`qt6ct` *can* appear on
  an explicit opt-in, so the "never by default" assertion isn't vacuously true. Also checks that
  the system layer (package) and user layer (`home/desktop.nix`'s spawn command) agree on the
  same binary, since `lib/desktop-roles.nix` is the only thing keeping those two from drifting
  apart. The three opt-in capability roles (`fileManagerExtras`, `gvfsBackends`, `theming`) get
  the same off-by-default-plus-positive-control pair, and the theming one additionally pins the
  **Arch** spellings — `adw-gtk-theme`, not nixpkgs' `adw-gtk3` — because one unknown target
  aborts the entire pacman transaction, so a name copied across from the NixOS table would take
  the whole desktop down rather than just itself.
- **`home-desktop`** — the user layer's provider dispatch. `gnome-keyring` renders a keyring unit
  with the table's own command; `oo7` renders **none**, because the pacman `oo7` package already
  ships a `--user` unit bound to `default.target` (reached before any compositor pulls in
  `graphical-session.target`), so a second one loses the `org.freedesktop.secrets` name race every
  time and sits permanently failed. Separate checks pin that oo7 nevertheless remains the
  *selected* provider — the state that keeps its credential-based unlock reachable — and that it
  never travels through nixdesktop's generic `command` escape hatch, which would render that
  duplicate unit *and* give a `Type=simple` daemon gnome-keyring's `forking` shape.
- **`audio-backend` / `home-audio`** — the real NixAudio modules publish a semantic
  `nixaudio.want`; the system backend resolves all current roles to the seven-package Arch floor,
  keeps SOF firmware hardware-gated, and contributes no AUR package. Both independent evaluation
  planes assert the proven ABI-matched Nix `pw-jack` + Nix-built JackTrip command, while the Home
  Manager backend is the sole owner of the distro client PATH.
- **`gcroot-guard`** — the check unit's PATH actually reaches `nix-store` (without it the check
  can't even run — the same PATH gap the module exists to catch); `failLoudly` flips the
  `ExecStart` `"-"` prefix; disabled ships no unit and no `nixarch-register` wrapper.
- **`shelly`** — off by default and contributes nothing to `pacman` until enabled; enabling adds
  exactly `"shelly"` to `pacman` and nothing to `aur` (it is the official CachyOS-repo package,
  not an AUR one); concatenates with a consumer's own `pacman` list rather than replacing it, the
  same property `desktop-backend` relies on.
- **`logrotate`** — off by default, contributing nothing to `pacman` and rendering no
  `environment.etc` entries at all; enabling adds exactly `"logrotate"` to `pacman` and
  concatenates with a consumer's own list. `dropins` entries render under `logrotate.d/<name>`
  (string values as `text`, also with `replaceExisting = true`), and enabling with no `dropins`
  declared adds none — this module ships no default rotation policy. This is also the first module
  in this suite to exercise `environment.etc`, so the stub gained that option (opaque
  `attrsOf attrs`, same shape as `systemd.services`/`users.groups`) to support it.

  The property this suite most wants to catch is now a **negative**: enabling must NOT render an
  `environment.etc."systemd/system/timers.target.wants/logrotate.timer"` entry. It used to, and
  that entry deadlocked activation on any host without logrotate already installed — see
  `studies/trusting-the-live-system.md`. What is checked instead is the replacement: a
  `nixarch-logrotate-enable-timer` oneshot exists when enabled and not when disabled; it is ordered
  `After=`/`Wants=` the package reconciler and does not hard-`Requires=` it; that reconcile unit
  name is cross-checked against the unit `modules/packages.nix` actually declares, so a rename over
  there fails here rather than silently turning the ordering into a reference to nothing; the unit
  is *not* `RemainAfterExit`, so it re-asserts the enable every activation; it carries the host
  PATH, without which `systemctl` does not resolve; and its script tests for the vendor unit
  **before** enabling (an order, not a presence) and explains a missing one by naming the package,
  the reconcile unit and `nixarch.packages.enable`. The module exposes
  `nixarch.logrotate.enableTimerScript` for that static-text pass, the same way `packages` exposes
  `reconcileScript`.
- **`pacman-cache`** — off by default, contributing no `/etc` entries, packages, masked units, or
  assertions; enabling with an empty `proxyUrl` fires an assertion; trailing `/` on `proxyUrl`
  is stripped so proxy URLs never gain a double slash; on the `"arch"` distro only
  `pacman.d/mirrorlist` is written (with `replaceExisting = true`, proxy `Server =` before fallback
  `Server =`) and no CachyOS lists or `systemd.maskedUnits` are emitted; on `"cachyos"` all three
  mirrorlists (`mirrorlist`, `cachyos-mirrorlist`, `cachyos-v3-mirrorlist`) are written and
  `systemd.maskedUnits` contains `cachyos-rate-mirrors.timer`; enabling `pruneLocalCache` adds
  `"pacman-contrib"` to `nixarch.packages.pacman` (concatenating with consumer lists) and writes
  the `PostTransaction` ALPM hook running `/usr/bin/paccache -rk<keepVersions>` (verified for `0`,
  `1`, and a custom `hookName`); adding an extra mirrorlist key or overriding `fallbackServers`
  preserves the remaining `mkDefault` mirrorlist entries and `proxyPath`. All evaluated configs are
  also swept by `etc-source` (`liveSourceOffenders`).
- **`pacman-repos`** — off by default, contributing no `/etc` entries, services, or assertions;
  on both `"cachyos"` and `"arch"`, renders `/etc/pacman.conf` (`mode = "0644"`,
  `replaceExisting = true`) with `[cachyos*]` repositories only on `"cachyos"` and custom
  sections appended after `[multilib]` (checked by `firstInfixIndex`) carrying `SigLevel =` and
  `Server =`; installs signed repository keys (inline string or Nix path via `builtins.readFile`)
  at `/etc/pacman.d/<name>.asc` (`mode = "0444"`, `replaceExisting = true`, always in `text`,
  never `source`); renders key oneshot units ordered before `nixarch-packages-reconcile.service`
  and after `local-fs.target` with host `PATH`, `pacman-key --init` guard, `--add`,
  `--lsign-key`, and `--list-keys`; renders DB bootstrap oneshot units ordered after
  `network-online.target` (plus the key unit when present) and before the reconciler, running
  `pacman -Sy --config "$conf" --noconfirm` against a private single-repo config with
  keep-existing-DB fallback (`exit 0` if present, `exit 1` if missing); unsigned repositories with
  `bootstrapDb = false` render only the config section and zero services; `managePacmanConf = false`
  omits `/etc/pacman.conf` while keeping repository units; custom `baseConfText` overrides the
  default base text; assertions catch `publicKey` without `fingerprint`, `fingerprint` without
  `publicKey`, invalid fingerprints, and invalid repo names (`/` and `]`). All valid evaluated
  configs are also swept by `etc-source` (`liveSourceOffenders`).
- **`foreign-service`** — an empty `nixarch.foreignServices` attrset is inert; string
  `configFiles` entries render as `text` with `replaceExisting = true` and a store-path
  `source`, while path entries render as `source` with `replaceExisting = true`; the bridge
  oneshot `nixarch-foreign-<name>-reapply` is wanted by `multi-user.target`, has
  `Type = "oneshot"`, `RemainAfterExit = true`, and forces `environment.PATH` to
  `hostPaths.hostPath`; `restartTriggers` includes each resolved `environment.etc.<dest>.source`
  and moves across two evaluations when file text changes; `restartUnits` renders
  `systemctl restart` before `reapply` without emitting the warning text, `reapply`-only omits
  `systemctl restart` and the warning, and an entry with neither `restartUnits` nor `reapply`
  renders the `WARNING neither restartUnits nor reapply` branch. Static script assertions read
  the internal read-only `reapplyScript` option.
- **`home-shell`** — off by default; enabling sets `programs.{fish,starship,zoxide,fzf}.enable`
  at `mkDefault`, and a consumer override (`programs.fish.enable = false`) wins without conflict.
- **`home-dev`** — off by default; enabling enables `programs.git` (`init.defaultBranch = "main"`,
  `pull.rebase`, `push.autoSetupRemote` at `mkDefault`), leaves `userName`/`userEmail` unset
  when `null` and writes them when set (staying inert when disabled), enables `programs.direnv`
  plus `nix-direnv`, and lets consumer overrides win over `mkDefault`.
- **`safety-upgrade`** — disabled renders no service or timer; enabling renders the oneshot
  service (low nice, idle I/O scheduling, retry on failure, three-per-four-hours start limit,
  not wanted by any target) and the persistent daily timer. The default `aurUser = null`
  compiles the AUR step out entirely; with `nixarch.safetyUpgrade.aurUser = "builder"` the
  script renders `runuser -u builder -- paru -Sua --noconfirm`. Composed with
  `modules/packages.nix` and an `assumeInstalled` entry, `--assume-installed` occurs exactly
  twice in the rendered script (splitting on it yields 3 parts) and reaches both
  `pacman -Syu` and the AUR helper — one occurrence would mean the AUR step was silently
  omitted. Static invariants pin `pacman -Syu --noconfirm` with no bare `pacman -Sy`, the
  pacman lock check, the ZFS pre-upgrade snapshot before (by offset) and aborting before the
  upgrade, the completed-transaction log derivation, the too-young result keeping, atomic
  textfile writes, default and custom metric names, `textfileDir = null` disabling metrics,
  and `gnused` on the script PATH.
- **`makepkg-cargo`** — disabled renders no `environment.etc` entries; enabled with neither
  `cargoConfigFile` nor `triples` fails an assertion; `lib.makepkgCargoEnv` tested directly on a
  TOML fixture keeps plain `[target.<triple>]` tables defining `linker`, ignores `cfg(...)` and
  linker-less tables, produces `triples`/`names`/`exportLines`, and shell-escapes linkers with
  special characters; enabled module with `cargoConfigFile` plus an explicit `triples` entry writes
  `/etc/makepkg.conf.d/90-nixarch-cargo.conf` (`replaceExisting = true`) exporting both variables,
  and custom `dropInName`/`linker` are honoured.
- **`client-path`** — disabled renders no `environment.etc` entries; the defaults render
  both `/etc/zsh/zshenv` and `/etc/fish/conf.d/10-system-manager-path.fish` with
  `replaceExisting = true` and the default bin directory in each; the zsh text filters the
  directory out of `path` before prepending it and exports `PATH` afterwards (by offset);
  the fish text uses `fish_add_path --path --move --prepend`; turning off either shell
  omits only its own file; a custom `binDir` and `fish.dropInName` reach both rendered files.
  All evaluated configs are also swept by `etc-source` (`liveSourceOffenders`).
- **`etc-source`** — the defect class above, guarded across every module rather than only the one
  that got it wrong. An `environment.etc` entry whose `source` is a plain absolute-path **string**
  pointing outside the store is an artefact built from live system state that nothing validates:
  system-manager renders it with a bare `ln -s`, which succeeds against a nonexistent target, and
  the resulting dangling link fails much later inside the activation engine's `fs::canonicalize`
  with a message naming a store path rather than the missing package. Neither Nix nor
  system-manager catches it — eval cannot know the target host's filesystem, and the build sandbox
  has no `/usr` at all — so this sweep does, over every evaluated config in the suite. A positive
  control feeds it the exact shape that broke a live host, so the sweep cannot pass by being
  vacuous. `foreign-service.nix` is also included in this sweep because it is the other module that
  writes `environment.etc` from caller-supplied values: a string handed to it must land in `text`,
  never in `source`.

## Running

Needs sibling `nixdesktop` and `nixaudio` checkouts for their paired backend sections. Override the
defaults with `--arg nixdesktop <path>` or `--arg nixaudio <path>` when either lives elsewhere.

```console
$ nix eval --raw .#checks.x86_64-linux.eval-checks.passedCount
226
$ nix-instantiate --eval --strict -A eval-checks.passedCount checks
```

A failing check throws before that derivation attribute even exists, with every failing check's
name and a `got: ...` detail — not just the first one:

```
error: nixarch eval-checks FAILED (1/214):
  - packages/prune-undeclared-defaults-off: got: true
```

## `nix flake check` runs a subset

`flake.nix` wires this suite in as `checks.<system>.eval-checks`, passing both domain checkouts as
null. `nix flake check` therefore skips the desktop and audio backend sections, and the result
derivation records that explicitly.

That preserves the family contract: a hub reads each domain module's option values but does not
take it as a flake input. The sibling-checkout defaults are outside the flake's copied source path,
so the standalone `nix-instantiate` invocation is the cross-repository check.
