# pacutils compatibility repair

This native Pacman package corrects CachyOS pacutils 0.15.0-3's incomplete
Pacman 7.1 port. It preserves the `DisableSandbox` alias, adds the omitted
network flag and libalpm accessor, and keeps all three granular flags independent.
It does not modify `/etc/pacman.conf` or change Pacman's sandbox policy.

The recipe starts from the current CachyOS package and the reviewed patch in
[CachyOS-PKGBUILDS commit 3f1a66b43bd2ce4f101de1b3d2b0e85e519dd7da](https://github.com/CachyOS/CachyOS-PKGBUILDS/commit/3f1a66b43bd2ce4f101de1b3d2b0e85e519dd7da).
The associated PR was closed without merging after its author's fork was deleted.
This recipe neither reopens that PR nor claims the fix has shipped upstream.
Release `3.1` distinguishes the operational repair while yielding to a future
distribution release `4`.

## Building

Build in an isolated Arch container through a BuildKit daemon you provide.
`build.sh` is the whole procedure; the flake exports it as `pacutils-build`
with `buildctl` on its `PATH`:

```sh
BUILDKIT_ADDR=tcp://<daemon address>:1234 \
SOURCE_COMMIT=<40-hex commit of this recipe> \
SOURCE_SHA256=<sha256 of that commit's source archive> \
  nix run github:corbet-nix/nixarch-corbet-ch#pacutils-build
```

Retain the source commit, builder image digest, installed package list, build
log, `.BUILDINFO`, and archive SHA-256. `makepkg` must verify the signed
upstream `v0.15.0` tag and both patch checksums, run upstream `make check`, and
run `test-sandbox.sh`. The latter checks defaults, alias expansion, independent
granular flags and includes against the builder's `pacman-conf`. Do not skip
source signatures or test failures. The flake check `pacutils-recipe` keeps the
checksums in the `PKGBUILD` equal to the files beside it.

The BuildKit daemon receives only this directory as build context. The base
image is pinned to an amd64 manifest digest. The build exports the package,
`.BUILDINFO`, installed builder package versions, checksums, source identity and
build log under the `PACUTILS_ARTIFACTS` path it prints (below `OUTPUT_ROOT`,
default `$TMPDIR`). The builder installs the exact target CachyOS Pacman
`7.1.0.r9.g54d9411-4` archive, pinned by SHA-256 and verified against its
detached CachyOS signature. Its signing fingerprint
`882DCFE48E2051D48E2562ABF3B607488DB35A47` is the same key used by the
[official CachyOS Docker builder](https://github.com/CachyOS/docker/blob/master/Dockerfile).
This matters because CachyOS adds a network-sandbox libalpm API that upstream
Arch's identically based Pacman does not provide. The builder overrides CachyOS's
`-march=native` default with generic `x86-64` flags and exports its build config.
No signatures are bypassed.

It never pushes a registry image or installs onto a host. Compilation uses two
jobs; its build command has a 2 GiB address-space limit, and the BuildKit request
has a 20 minute timeout (`BUILD_TIMEOUT`). Failed artifacts remain evidence, not
releases.

## Installing

Installation is an explicit one-time `pacman -U` of the reviewed archive, with
normal dependency and file conflict checks. There is no second package manager,
repository, host service, config workaround or automatic installation hook.
Before installing, inspect the package with `pacman -Qip` and preview with
`pacman -Up --print`; afterward check package integrity and confirm `pacconf`
accepts the unchanged host configuration without warnings. Keep the previous
signed distribution archive available for rollback.
