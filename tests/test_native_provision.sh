# shellcheck shell=bash disable=SC2016  # stub bodies are single-quoted on purpose: they expand inside the stub
# native-provision: parsing Alpine's release index, and the loop image that holds every container is
# never re-created. adb is a stub that logs its calls; the run ends at the first command the stub refuses.
# shellcheck disable=SC1091
source bin/lib.sh
assert_eq "alpine-minirootfs-3.24.4-aarch64.tar.gz 4b14c18f7e90a063b61462ea1462a5732c154bf6adad594974fe6487cd98a8de" \
  "$(alpine_minirootfs_entry tests/fixtures/alpine-latest-releases.yaml)" "alpine_minirootfs_entry: file and sha256 of the minirootfs"
assert_fails "alpine_minirootfs_entry: no minirootfs exits 1" alpine_minirootfs_entry /dev/null
np_run() { # <loop image exists: yes|no> [repositories on the China mirror: yes|no] -> the stub adb call log
  local d; d=$(mktemp -d); mkdir "$d/bin"
  cat > "$d/bin/adb" <<STUB
#!/bin/bash
echo "\$*" >> "$d/calls"
case "\$*" in
  *get-state*) echo device ;;
  *"shell id -u"*) echo 0 ;;
  *"test -x /data/docker-node/root/bin/busybox"*) exit 0 ;;
  *"sed -i"*) exit 0 ;;
  *"grep -q mirrors.aliyun.com"*) [ "${2:-yes}" = yes ] ;;
  *"test -f /data/docker-node/docker.ext4"*) [ "$1" = yes ] ;;
  *truncate*) exit 0 ;;
  *) exit 1 ;;
esac
STUB
  chmod +x "$d/bin/adb"
  LOG_FILE="$d/log" PATH="$d/bin:$PATH" timeout 10 bin/native-provision 10.9.8.7:5555 >/dev/null 2>&1
  cat "$d/calls"; rm -rf "$d"
}
assert_eq "" "$(np_run yes | grep -E 'truncate|mke2fs')" "native-provision never re-creates an existing loop image"
assert_eq "yes" "$(np_run no | grep -q 'truncate -s 64G /data/docker-node/docker.ext4' && echo yes)" "native-provision creates a missing loop image"
assert_eq "yes" "$(np_run no | grep 'truncate -s 64G' | grep -q 'chmod 600 /data/docker-node/docker.ext4' && echo yes)" "native-provision makes a new loop image readable by root only"
assert_eq "" "$(np_run no no | grep -E 'docker.ext4')" "native-provision stops when the chroot's packages would come from dl-cdn"
assert_eq "yes" "$(np_run yes | grep 'sed -i' | grep -q 'chroot /data/docker-node/root' && echo yes)" "native-provision rewrites the repositories with the chroot's own sed"
