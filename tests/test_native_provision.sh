# shellcheck shell=bash disable=SC2016  # stub bodies are single-quoted on purpose: they expand inside the stub
# native-provision: parsing Alpine's release index, and the loop image that holds every container is
# never re-created. adb is a stub that logs its calls; the run ends at the first command the stub refuses.
# shellcheck disable=SC1091
source bin/lib.sh
assert_eq "alpine-minirootfs-3.24.4-aarch64.tar.gz 4b14c18f7e90a063b61462ea1462a5732c154bf6adad594974fe6487cd98a8de" \
  "$(alpine_minirootfs_entry tests/fixtures/alpine-latest-releases.yaml)" "alpine_minirootfs_entry: file and sha256 of the minirootfs"
assert_fails "alpine_minirootfs_entry: no minirootfs exits 1" alpine_minirootfs_entry /dev/null
np_run() { # <loop image: yes|no|error> [repositories on the China mirror: yes|no] -> the stub adb call log, then
  # "fake: …" lines for every truncate/mke2fs/chmod the guard really ran
  local d; d=$(mktemp -d); mkdir "$d/bin" "$d/fake"
  for c in truncate mke2fs chmod; do printf '#!/bin/sh\necho "fake: %s $*" >> "%s/calls"\n' "$c" "$d" > "$d/fake/$c"; done
  chmod +x "$d/fake/"*; { [ "$1" = yes ] || [ "$1" = error ]; } && : > "$d/docker.ext4"
  cat > "$d/bin/adb" <<STUB
#!/bin/bash
echo "\$*" >> "$d/calls"
case "\$*" in
  *get-state*) echo device ;;
  *"shell id -u"*) echo 0 ;;
  *"chmod 700 /data/docker-node"*|*"setprop persist.adb.tcp.port"*) exit 0 ;;
  *"test -x /data/docker-node/root/bin/busybox"*) exit 0 ;;
  *"sed -i"*) exit 0 ;;
  *"grep -q mirrors.aliyun.com"*) [ "${2:-yes}" = yes ] ;;
  *"/data/docker-node/docker.ext4"*)   # the guard: run the remote snippet here, against a temp image
    # error: adb's transport fails once (no answer at all), then works again
    [ "$1" = error ] && [ ! -e "$d/hiccup" ] && { : > "$d/hiccup"; exit 1; }
    cmd=\$(printf '%s ' "\$@" | sed 's#^-s [^ ]* shell ##; s#/data/docker-node/docker.ext4#$d/docker.ext4#g')
    PATH="$d/fake:\$PATH" sh -c "\$cmd" ;;
  *) exit 1 ;;
esac
STUB
  chmod +x "$d/bin/adb"
  LOG_FILE="$d/log" PATH="$d/bin:$PATH" timeout 10 bin/native-provision 10.9.8.7:5555 >/dev/null 2>&1
  cat "$d/calls"; rm -rf "$d"
}
assert_eq "" "$(np_run yes | grep '^fake:')" "native-provision never re-creates an existing loop image"
assert_eq "yes" "$(np_run no | grep -q '^fake: truncate -s 64G' && echo yes)" "native-provision creates a missing loop image"
out=$(np_run error)
assert_eq "" "$(echo "$out" | grep -E '^fake:|docker-node.sh')" "native-provision stops, touching nothing, when one adb hiccup hides whether the loop image exists"
assert_eq "yes" "$(np_run no | grep -q '^fake: chmod 600 ' && echo yes)" "native-provision makes a new loop image readable by root only"
assert_eq "" "$(np_run no no | grep -E 'docker.ext4')" "native-provision stops when the chroot's packages would come from dl-cdn"
assert_eq "yes" "$(np_run yes | grep 'sed -i' | grep -q 'chroot /data/docker-node/root' && echo yes)" "native-provision rewrites the repositories with the chroot's own sed"
# a run that gets as far as step 6: every adb command succeeds except the hook's "up"; curl and the operator key
# are stubbed so no real Dokploy call happens
np_full_run() { # -> the stub adb call log
  local d; d=$(mktemp -d); mkdir -p "$d/bin" "$d/home/.ssh"
  echo "ssh-ed25519 OPERATOR x" > "$d/home/.ssh/id_ed25519.pub"
  cat > "$d/bin/adb" <<STUB
#!/bin/bash
echo "\$*" >> "$d/calls"
case "\$*" in
  *"shell id -u"*) echo 0 ;;
  *"chmod 700 /data/docker-node"*|*"setprop persist.adb.tcp.port"*) exit 0 ;;
  *"docker-node.sh up"*) exit 1 ;;
  *"/data/docker-node/docker.ext4"*) echo present ;;
  *) exit 0 ;;
esac
STUB
  printf '#!/bin/bash\necho %q\n' '[{"sshKeyId":"46etDVagTkjFQka2nEbhV","publicKey":"ssh-ed25519 DOKPLOY x"}]' > "$d/bin/curl"
  chmod +x "$d/bin/"*
  HOME="$d/home" DOKPLOY_TOKEN=x LOG_FILE="$d/log" PATH="$d/bin:$PATH" timeout 20 bin/native-provision 10.9.8.7:5555 >/dev/null 2>&1
  cat "$d/calls"; rm -rf "$d"
}
calls=$(np_full_run)
assert_eq "yes" "$(echo "$calls" | grep 'apk add' | grep -q 'iptables-legacy' && echo yes)" "native-provision installs Alpine's legacy iptables (the kernel has no nf_tables)"
assert_eq "yes" "$(echo "$calls" | grep -q 'ln -sf /usr/sbin/iptables-legacy /data/docker-node/root/usr/local/sbin/iptables' && echo yes)" "native-provision makes legacy iptables the chroot's default for Docker"
assert_eq "yes" "$(echo "$calls" | grep -q 'ln -sf /usr/sbin/ip6tables-legacy-restore /data/docker-node/root/usr/local/sbin/ip6tables-restore' && echo yes)" "native-provision covers ip6tables and the save/restore tools too"
assert_eq "False" "$(python3 -I -c 'import json; print(json.load(open("native/daemon.json"))["features"]["containerd-snapshotter"])')" "native daemon.json turns off the containerd image store, as on the guests"
assert_eq "yes" "$(np_full_run | grep -qE 'chmod 700 /data/docker-node($| &&)' && echo yes)" "native-provision makes /data/docker-node private (adb root's umask is 0)"
assert_eq "yes" "$(np_full_run | grep -q 'setprop persist.adb.tcp.port 5555' && echo yes)" "native-provision keeps network adb on 5555 across reboots (persist.adb.tcp.port)"
assert_eq "yes" "$(np_full_run | grep -q "sed -i 's#^root:x:0:0:root:/root:/bin/sh#root:x:0:0:root:/root:/bin/bash#' /etc/passwd" && echo yes)" "native-provision gives root bash as its login shell (Dokploy's setup runs through it)"
