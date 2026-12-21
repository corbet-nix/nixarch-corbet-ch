# SPDX-License-Identifier: MIT OR Apache-2.0
# modules/pacman-repos.nix — declarative /etc/pacman.conf and custom (optionally
# signed) pacman repositories, with key import/local-signing and isolated
# single-repository database bootstrap units.
#
# WHY OWNING /etc/pacman.conf USES replaceExisting = true. pacman has no drop-in
# directory for repository definitions (`Include =` has to live in the main file),
# and installers create /etc/pacman.conf before system-manager ever runs. Without
# `replaceExisting = true`, system-manager silently skips an existing file. When
# the distribution ships an update to pacman.conf, it arrives as a `.pacnew` file
# that can be folded back into `baseConfText`.
#
# WHY CUSTOM REPOSITORIES ARE APPENDED AFTER BASE REPOSITORIES. pacman searches
# repositories in file order and lets the first match win regardless of version.
# Appending custom sections after `[multilib]` ensures official and derivative
# repositories win any package-name collision.
#
# WHY PUBLIC KEYS GO INTO `text`, NEVER `source`. Path values are read at
# evaluation time via `builtins.readFile` so the installed `/etc/pacman.d/<name>.asc`
# entry always stores inline content rather than a path string that could bypass
# the store or dangle on a target host.
#
# WHY THE KEY AND DB UNITS SET PATH INSIDE THE SCRIPT. system-manager replaces
# unit PATH with its own Nix tools (no `/usr/bin`), and `pacman-key` resolves
# helpers such as `gpg` and `awk` through PATH. Exporting the Arch host PATH from
# `lib/host-path.nix` inside the script avoids colliding with system-manager's
# own unit environment definition.
#
# WHY DATABASE BOOTSTRAP USES A PRIVATE SINGLE-REPO CONFIG. libalpm aborts upgrade
# preparation if any configured repository has never had its `.db` downloaded, yet
# running a bare `pacman -Sy` would cause a partial upgrade. Syncing only the
# custom repository from a temporary config refreshes that database alone without
# touching any other repository. If a refresh fails and the database already
# exists, the unit keeps it and exits 0; if no database exists yet, it exits 1.
{ config, lib, ... }:
let
  cfg = config.nixarch.pacmanRepos;
  distro = config.nixarch.packages.distro or "arch";
  hostPaths = import ../lib/host-path.nix { inherit lib; };

  cachyosRepoSections = lib.optionalString (distro == "cachyos") ''
    [cachyos-v3]
    Include = /etc/pacman.d/cachyos-v3-mirrorlist

    [cachyos-core-v3]
    Include = /etc/pacman.d/cachyos-v3-mirrorlist

    [cachyos-extra-v3]
    Include = /etc/pacman.d/cachyos-v3-mirrorlist

    [cachyos]
    Include = /etc/pacman.d/cachyos-mirrorlist

  '';

  defaultBaseConf = ''
    [options]
    DisableSandbox
    HoldPkg = pacman glibc
    Architecture = auto
    CheckSpace
    ParallelDownloads = 5
    DownloadUser = alpm
    SigLevel = Required DatabaseOptional
    LocalFileSigLevel = Optional

    ${cachyosRepoSections}[core]
    Include = /etc/pacman.d/mirrorlist

    [extra]
    Include = /etc/pacman.d/mirrorlist

    [multilib]
    Include = /etc/pacman.d/mirrorlist
  '';

  mkRepoSection = name: repo: ''
    [${name}]
    SigLevel = ${repo.sigLevel}
    Server = ${repo.server}
  '';

  customSections = lib.mapAttrsToList (
    name: repo: lib.removeSuffix "\n" (mkRepoSection name repo)
  ) cfg.repos;

  pacmanConfText =
    lib.concatStringsSep "\n\n" ([ (lib.removeSuffix "\n" cfg.baseConfText) ] ++ customSections) + "\n";

  keyTextOf =
    repo: if builtins.isPath repo.publicKey then builtins.readFile repo.publicKey else repo.publicKey;

  pacmanConfEtcEntry = lib.optionalAttrs cfg.managePacmanConf {
    "pacman.conf" = {
      replaceExisting = true;
      mode = "0644";
      text = pacmanConfText;
    };
  };

  keyEtcEntries = lib.mapAttrs' (
    name: repo:
    lib.nameValuePair "pacman.d/${name}.asc" {
      replaceExisting = true;
      mode = "0444";
      text = keyTextOf repo;
    }
  ) (lib.filterAttrs (_: repo: repo.publicKey != null) cfg.repos);

  mkKeyService =
    name: repo:
    let
      fpr = if repo.fingerprint != null then repo.fingerprint else "";
    in
    {
      description = "Import and locally sign the ${name} repository key";
      wantedBy = [ "multi-user.target" ];
      before = [ "nixarch-packages-reconcile.service" ];
      after = [ "local-fs.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -eu
        PATH=${hostPaths.hostPath}
        export PATH
        key=${lib.escapeShellArg "/etc/pacman.d/${name}.asc"}
        fpr=${lib.escapeShellArg fpr}
        [ -f /etc/pacman.d/gnupg/pubring.kbx ] || /usr/bin/pacman-key --init
        /usr/bin/pacman-key --add "$key"
        /usr/bin/pacman-key --lsign-key "$fpr"
        /usr/bin/pacman-key --list-keys "$fpr" >/dev/null
      '';
    };

  mkDbService =
    name: repo:
    let
      keyUnit = lib.optional (repo.publicKey != null) "${repo.keyServiceName}.service";
    in
    {
      description = "Fetch the ${name} repository database (this repository only)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ] ++ keyUnit;
      wants = [ "network-online.target" ] ++ keyUnit;
      before = [ "nixarch-packages-reconcile.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -eu
        PATH=${hostPaths.hostPath}
        export PATH
        svc_name=${lib.escapeShellArg repo.dbServiceName}
        dbroot=$(pacman-conf DBPath 2>/dev/null || true)
        [ -n "$dbroot" ] || dbroot=/var/lib/pacman/
        dbpath="''${dbroot%/}/sync/${name}.db"
        conf=$(mktemp)
        trap 'rm -f "$conf"' EXIT
        printf '%s\n' \
          '[options]' \
          'DisableSandbox' \
          'Architecture = auto' \
          'SigLevel = Required DatabaseRequired' \
          "DBPath = $dbroot" \
          ${lib.escapeShellArg "[${name}]"} \
          ${lib.escapeShellArg "SigLevel = ${repo.sigLevel}"} \
          ${lib.escapeShellArg "Server = ${repo.server}"} > "$conf"
        if pacman -Sy --config "$conf" --noconfirm; then
          exit 0
        fi
        if [ -f "$dbpath" ]; then
          echo "$svc_name: refresh failed; keeping the existing database $dbpath" >&2
          exit 0
        fi
        echo "$svc_name: no database at $dbpath and the fetch failed -- package transactions on this host cannot prepare until it exists" >&2
        exit 1
      '';
    };

  keyServices = lib.mapAttrs' (
    name: repo: lib.nameValuePair repo.keyServiceName (mkKeyService name repo)
  ) (lib.filterAttrs (_: repo: repo.publicKey != null) cfg.repos);

  dbServices = lib.mapAttrs' (
    name: repo: lib.nameValuePair repo.dbServiceName (mkDbService name repo)
  ) (lib.filterAttrs (_: repo: repo.bootstrapDb) cfg.repos);

  repoAssertions = lib.concatLists (
    lib.mapAttrsToList (name: repo: [
      {
        assertion = builtins.match "^[a-z0-9][a-z0-9._-]*$" name != null;
        message = "nixarch.pacmanRepos.repos.${name}: repository name must match ^[a-z0-9][a-z0-9._-]*$.";
      }
      {
        assertion = repo.server != "";
        message = "nixarch.pacmanRepos.repos.${name}.server must be non-empty.";
      }
      {
        assertion = (repo.publicKey != null) == (repo.fingerprint != null);
        message = "nixarch.pacmanRepos.repos.${name}: publicKey and fingerprint must either both be set or both be null.";
      }
      {
        assertion = repo.fingerprint == null || builtins.match "^[0-9A-F]{40}$" repo.fingerprint != null;
        message = "nixarch.pacmanRepos.repos.${name}.fingerprint must be 40 uppercase hexadecimal characters.";
      }
    ]) cfg.repos
  );
in
{
  options.nixarch.pacmanRepos = {
    enable = lib.mkEnableOption "declarative /etc/pacman.conf and custom pacman repositories";

    managePacmanConf = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether to render `/etc/pacman.conf` with `replaceExisting = true` and
        mode `0644`. Set to `false` to manage `/etc/pacman.conf` elsewhere while
        still generating key and database bootstrap units for declared repos.
      '';
    };

    baseConfText = lib.mkOption {
      type = lib.types.lines;
      default = defaultBaseConf;
      description = ''
        Base `/etc/pacman.conf` contents placed before any custom repository
        sections. Generated by default from `config.nixarch.packages.distro`
        (`"arch"` or `"cachyos"`) and overridable by consumers.
      '';
    };

    repos = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              server = lib.mkOption {
                type = lib.types.str;
                description = "Repository `Server =` URL (for example `http://repo.example/custom/$arch`).";
              };

              sigLevel = lib.mkOption {
                type = lib.types.str;
                default = "Required";
                description = "Repository `SigLevel =` setting written into its section and bootstrap config.";
              };

              publicKey = lib.mkOption {
                type = lib.types.nullOr (lib.types.either lib.types.path lib.types.str);
                default = null;
                description = ''
                  Armored public key content as a string, or a Nix path read via
                  `builtins.readFile` into `text`. Installed at
                  `/etc/pacman.d/<name>.asc` with mode `0444`.
                '';
              };

              fingerprint = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = ''
                  40-character uppercase hexadecimal fingerprint of `publicKey`.
                  Required if and only if `publicKey` is non-null.
                '';
              };

              bootstrapDb = lib.mkOption {
                type = lib.types.bool;
                default = true;
                description = ''
                  Whether to create a oneshot unit that fetches this repository's
                  database alone via a temporary single-repo config before
                  `nixarch-packages-reconcile.service`.
                '';
              };

              keyServiceName = lib.mkOption {
                type = lib.types.str;
                default = "${name}-key";
                description = "Systemd service name (without `.service`) for the key import/local-sign unit.";
              };

              dbServiceName = lib.mkOption {
                type = lib.types.str;
                default = "${name}-db";
                description = "Systemd service name (without `.service`) for the database bootstrap unit.";
              };
            };
          }
        )
      );
      default = { };
      description = "Custom pacman repositories appended after `baseConfText`.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = repoAssertions;
    environment.etc = pacmanConfEtcEntry // keyEtcEntries;
    systemd.services = keyServices // dbServices;
  };
}
