FROM archlinux:base-devel@sha256:6fffcf3bdd36db50c688ec6dbb3cbf563eea7386f952bff0d697af98077ff2a3 AS build
RUN pacman -Syu --noconfirm --needed git perl libmakepkg-dropins && useradd --create-home builder && \
    install -d -o builder -g builder /work /out
# CachyOS adds a network-sandbox libalpm accessor absent from upstream Arch.
# Match the exact target ABI; verify the pinned archive and its detached signature.
RUN curl --fail --show-error --location --output /tmp/pacman.pkg.tar.zst https://mirror.cachyos.org/repo/x86_64/cachyos/pacman-7.1.0.r9.g54d9411-4-x86_64.pkg.tar.zst && \
    curl --fail --show-error --location --output /tmp/pacman.pkg.tar.zst.sig https://mirror.cachyos.org/repo/x86_64/cachyos/pacman-7.1.0.r9.g54d9411-4-x86_64.pkg.tar.zst.sig && \
    printf 'a90544a46975a3cfd483d71ae4f94da0ac8d97faa6083eafc5babd6ac5d56edb  /tmp/pacman.pkg.tar.zst\n2ab171c42eb7add4ea4de186fda5d7e76514b8b30808ef10674827e284599fda  /tmp/pacman.pkg.tar.zst.sig\n' | sha256sum --check --strict && \
    pacman-key --init && \
    pacman-key --recv-keys 882DCFE48E2051D48E2562ABF3B607488DB35A47 --keyserver hkps://keyserver.ubuntu.com && \
    pacman-key --lsign-key 882DCFE48E2051D48E2562ABF3B607488DB35A47 && \
    pacman-key --verify /tmp/pacman.pkg.tar.zst.sig /tmp/pacman.pkg.tar.zst && \
    pacman -U --noconfirm /tmp/pacman.pkg.tar.zst && \
    test "$(pacman -Q pacman)" = 'pacman 7.1.0.r9.g54d9411-4'
COPY --chown=builder:builder PKGBUILD *.patch test-sandbox.sh /work/
USER builder
WORKDIR /work
RUN ulimit -v 2097152; \
    gpg --batch --keyserver hkps://keyserver.ubuntu.com --recv-keys 0016846EDD8432261C62CB63DF3891463C352040 && \
    printf '%s\n' 'source /etc/makepkg.conf' \
      'CFLAGS="${CFLAGS//-march=native/-march=x86-64 -mtune=generic}"' \
      'CXXFLAGS="${CXXFLAGS//-march=native/-march=x86-64 -mtune=generic}"' \
      'MAKEFLAGS="-j2"' 'COMPRESSZST=(zstd -c -T2 -q -)' > makepkg.conf && \
    makepkg --config /work/makepkg.conf --noconfirm && \
    cp pacutils-0.15.0-3.1-x86_64.pkg.tar.zst /out/ && \
    bsdtar -xOf /out/pacutils-0.15.0-3.1-x86_64.pkg.tar.zst .BUILDINFO > /out/BUILDINFO && \
    pacman -Q > /out/builder-packages.txt && \
    cp makepkg.conf /out/makepkg.conf && \
    cd /out && sha256sum *.pkg.tar.zst > SHA256SUMS
FROM scratch
COPY --from=build /out/ /
