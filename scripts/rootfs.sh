#!/usr/bin/env bash
# Build the runtime rootfs from the Debian Samba packages (runs in the build stage).
set -euxo pipefail

ROOT=/out/rootfs
MULTIARCH=$(dpkg-architecture -qDEB_HOST_MULTIARCH)

mkdir -p \
  "$ROOT/usr/sbin" \
  "$ROOT/usr/bin" \
  "$ROOT/usr/lib/$MULTIARCH" \
  "$ROOT/usr/share" \
  "$ROOT/etc" \
  "$ROOT/var/lib/samba/private" \
  "$ROOT/var/lib/samba/usershares" \
  "$ROOT/var/log/samba" \
  "$ROOT/var/cache/samba" \
  "$ROOT/run/samba" \
  "$ROOT/run/lock/samba"

cp -a /usr/sbin/smbd /usr/sbin/nmbd "$ROOT/usr/sbin/"
for bin in smbpasswd pdbedit testparm smbcontrol smbstatus smbclient; do
  cp -a "/usr/bin/$bin" "$ROOT/usr/bin/"
done
cp -a /usr/bin/tini "$ROOT/usr/bin/"

cp -a "/usr/lib/$MULTIARCH/samba" "$ROOT/usr/lib/$MULTIARCH/"
cp -a /usr/share/samba "$ROOT/usr/share/"
cp -a /usr/share/zoneinfo "$ROOT/usr/share/"
cp -a /etc/services "$ROOT/etc/"
cp -a /etc/localtime "$ROOT/etc/"

chmod 0700 "$ROOT/var/lib/samba/private"
chmod 1775 "$ROOT/var/lib/samba/usershares"
chown 0:988 "$ROOT/var/lib/samba/usershares"

# Collect the shared libraries of the binaries and every Samba module.
{
  ldd /usr/sbin/smbd 2>/dev/null || true
  ldd /usr/sbin/nmbd 2>/dev/null || true
  for bin in smbpasswd pdbedit testparm smbcontrol smbstatus smbclient tini; do
    ldd "/usr/bin/$bin" 2>/dev/null || true
  done
  find "/usr/lib/$MULTIARCH/samba" -name '*.so*' -print0 |
    while IFS= read -r -d '' f; do ldd "$f" 2>/dev/null || true; done
} | awk '/=> \// {print $3} /^\// {print $1}' | sort -u | while read -r lib; do
  [ -e "$lib" ] || continue
  case "$lib" in
    */ld-linux*|*/ld64.so*) continue ;;
    /lib/*) dest="$ROOT/usr$lib" ;;
    /lib64/*) dest="$ROOT/usr$lib" ;;
    *) dest="$ROOT$lib" ;;
  esac
  # /lib is usrmerged on trixie; keep the runtime path under /usr/lib.
  if [ -e "$dest" ]; then continue; fi
  mkdir -p "$(dirname "$dest")"
  cp -aL "$lib" "$dest"
done

# NSS modules are dlopen'd, so ldd does not show them.
find /lib /usr/lib -name 'libnss_*.so*' -print0 2>/dev/null |
  while IFS= read -r -d '' f; do
    case "$f" in
      /lib/*) dest="$ROOT/usr$f" ;;
      /lib64/*) dest="$ROOT/usr$f" ;;
      *) dest="$ROOT$f" ;;
    esac
    mkdir -p "$(dirname "$dest")"
    cp -aL "$f" "$dest"
  done

# Sanity check: the entrypoint and the admin tools must resolve.
for bin in /usr/sbin/smbd /usr/sbin/nmbd /usr/bin/smbclient /usr/bin/smbpasswd; do
  test -x "$ROOT$bin"
done
