# shellcheck shell=bash disable=SC2016  # stub bodies are single-quoted on purpose: they expand inside the stub
# native/docker-node: the Magisk service.d hook of a native node. Every external command is a stub that logs
# its call; PROC_MOUNTS and pidof decide what already runs, so a second run can be checked for idempotency.
dn_run() { # <mounted: yes|no> <running: yes|no> <subcommand> → the stub call log (paths under ROOT shown as R)
  local d; d=$(mktemp -d); mkdir -p "$d/bin" "$d/root/etc"
  for c in chroot chcon setprop stop start setsid; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$c" "$d" > "$d/bin/$c"; done
  printf '#!/bin/sh\ncase "$1" in sys.boot_completed) echo 1 ;; service.adb.tcp.port) echo "" ;; esac\n' > "$d/bin/getprop"
  printf '#!/bin/sh\necho "mount $*" >> "%s/calls"\n[ "${MOUNT_FAILS:-0}" = 0 ]\n' "$d" > "$d/bin/mount"
  printf '#!/bin/sh\n[ "%s" = yes ]\n' "$2" > "$d/bin/pidof"; cp "$d/bin/pidof" "$d/bin/pgrep"
  printf '#!/bin/sh\necho "ip $*" >> "%s/calls"\ncase "$*" in *"route show table wlan0"*) echo "default via 192.168.15.1 dev wlan0 proto static" ;; esac\n' "$d" > "$d/bin/ip"
  printf '#!/bin/sh\necho "ping $*" >> "%s/calls"\nexit 1\n' "$d" > "$d/bin/ping"
  chmod +x "$d/bin/"*; : > "$d/calls"; : > "$d/mounts"
  if [ "$1" = yes ]; then for m in var/lib/docker proc sys dev dev/pts; do echo "x $d/root/$m x rw 0 0" >> "$d/mounts"; done; fi
  ROOT="$d/root" IMG="$d/docker.ext4" PROC_MOUNTS="$d/mounts" KEEPALIVE_INTERVAL=0.05 IP=ip PATH="$d/bin:$PATH" \
    timeout 1 sh native/docker-node "$3" >/dev/null 2>&1; echo "rc=$?" >> "$d/calls"
  sed "s#$d/root#R#g; s#$d#D#g" "$d/calls"; echo "--resolv"; cat "$d/root/etc/resolv.conf" 2>/dev/null; rm -rf "$d"
}
out=$(dn_run no no up)
assert_eq "yes" "$(echo "$out" | grep -q '^mount -o loop -t ext4 D/docker.ext4 R/var/lib/docker' && echo yes)" "docker-node up mounts the loop image on a fresh boot"
assert_eq "yes" "$(echo "$out" | grep -q '^chroot R .*dockerd' && echo yes)" "docker-node up starts dockerd in the chroot on a fresh boot"
assert_eq "yes" "$(echo "$out" | grep -q '^chroot R .*sshd' && echo yes)" "docker-node up starts sshd in the chroot on a fresh boot"
assert_eq "setprop service.adb.tcp.port 5555" "$(echo "$out" | grep '^setprop')" "docker-node up turns on network adb at boot"
assert_eq $'stop cameraserver\nstop vendor.camera-provider-2-4' "$(echo "$out" | grep '^stop' | grep camera)" "docker-node up stops the camera services"
assert_eq "nameserver 192.168.15.1" "$(echo "$out" | sed -n '/^--resolv/,$p' | tail -1)" "docker-node mount points the chroot's DNS at the Wi-Fi gateway"
out=$(dn_run yes yes up)
assert_eq "" "$(echo "$out" | grep -E '^mount|dockerd|sshd')" "docker-node up is idempotent"
assert_eq "yes" "$([ "$(dn_run no no keepalive | grep -c '^ping .*100.64.0.7')" -ge 3 ] && echo yes)" "docker-node keepalive keeps pinging after failures"
assert_eq "chcon u:object_r:vold_data_file:s0 D/docker.ext4" "$(dn_run no no mount | grep '^chcon')" "docker-node mount labels the loop image so the kernel's loop device may read it"
out=$(MOUNT_FAILS=1 dn_run no no up)
assert_eq "rc=1" "$(echo "$out" | grep '^rc=')" "docker-node up fails when a mount fails"
assert_eq "" "$(echo "$out" | grep -E 'dockerd|sshd')" "docker-node up starts nothing when a mount fails"
