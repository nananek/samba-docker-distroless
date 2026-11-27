#!/usr/bin/env bash
# Smoke test for samba-docker-distroless. Usage: smoke-test.sh <image>
set -euo pipefail

image=${1:?usage: smoke-test.sh <image>}
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
suffix=$$
container="samba-smoke-${suffix}"

cleanup() {
  docker rm -f "$container" >/dev/null 2>&1 || true
  # smbd may create root-owned files (e.g. log/cores) in the bind mounts.
  docker run --rm -v "$work:/w" busybox:stable sh -c 'rm -rf /w/*' >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

mkdir -p "$work/state/private" "$work/cache" "$work/log" "$work/storage"

# 1. Config must parse, and the image must have no shell/package manager.
docker run --rm \
  -v "${root}/tests/smb.conf:/etc/samba/smb.conf:ro" \
  --entrypoint /usr/bin/testparm "$image" -s >/dev/null

absent() {
  local path=$1
  shift
  if docker run --rm --entrypoint "$path" "$image" "$@" >/dev/null 2>&1; then
    echo "unexpected executable in image: $path" >&2
    exit 1
  fi
}
absent /bin/sh -c true
absent /bin/bash -c true
absent /usr/bin/apt-get --version
absent /usr/bin/dpkg --version

# 2. Record the Samba version.
version=$(docker run --rm --entrypoint /usr/sbin/smbd "$image" --version 2>&1 \
  | sed -n 's/^Version \([0-9.]*\).*/\1/p' | head -n1)
test -n "$version"
echo "samba version: $version"

# 3. Create a passdb user, then start smbd with the test config.
printf 'smoke\nsmoke\n' | docker run --rm -i \
  --tmpfs /tmp --tmpfs /run/samba \
  -v "$work/state:/var/lib/samba" \
  -v "$work/cache:/var/cache/samba" \
  -v "${root}/tests/smb.conf:/etc/samba/smb.conf:ro" \
  --entrypoint /usr/bin/smbpasswd "$image" -s -a smbuser >/dev/null

docker run -d --name "$container" \
  --tmpfs /tmp --tmpfs /run/samba \
  -v "$work/storage:/srv/storage" \
  -v "$work/state:/var/lib/samba" \
  -v "$work/cache:/var/cache/samba" \
  -v "$work/log:/var/log/samba" \
  -v "${root}/tests/smb.conf:/etc/samba/smb.conf:ro" \
  --cap-drop ALL \
  --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add DAC_READ_SEARCH \
  --cap-add FSETID --cap-add FOWNER --cap-add SETGID --cap-add SETUID \
  --cap-add NET_BIND_SERVICE \
  "$image" >/dev/null

smb() {
  docker run --rm --network "container:$container" \
    -v "$work:/work:ro" \
    --entrypoint /usr/bin/smbclient "$image" --client-protection=encrypt "$@"
}

for _ in $(seq 1 30); do
  if smb -L localhost -m SMB3 -U 'smbuser%smoke' >/dev/null 2>&1; then break; fi
  sleep 1
done
if ! smb -L localhost -m SMB3 -U 'smbuser%smoke' >/dev/null; then
  echo "--- smbd log ---" >&2
  docker logs "$container" >&2 || true
  exit 1
fi

# 4. Write through the share and verify the file on disk.
echo smoke >"$work/hello.txt"
if ! smb //localhost/storage -m SMB3 -U 'smbuser%smoke' \
    -c 'put /work/hello.txt hello.txt; ls' >/dev/null; then
  echo "--- smbd log ---" >&2
  docker logs "$container" >&2 || true
  exit 1
fi
test "$(cat "$work/storage/hello.txt")" = smoke

# 5. Record image size.
bytes=$(docker image inspect -f '{{.Size}}' "$image")
awk -v b="$bytes" 'BEGIN { printf "image size: %.1f MiB\n", b / 1048576 }'
