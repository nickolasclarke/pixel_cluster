# shellcheck shell=bash disable=SC2016  # stub bodies are single-quoted on purpose: they expand inside the stub
# native/docker-node: the Magisk service.d hook of a native node. Every external command is a stub that logs
# its call; PROC_MOUNTS and pidof decide what already runs, so a second run can be checked for idempotency.
dn_run() { # <mounted: yes|no> <running: yes|no> <subcommand> → the stub call log (paths under ROOT shown as R)
  local d; d=$(mktemp -d); mkdir -p "$d/bin" "$d/root/etc"
  for c in chroot chcon setprop stop start setsid; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$c" "$d" > "$d/bin/$c"; done
  printf '#!/bin/sh\ncase "$1" in sys.boot_completed) echo 1 ;; service.adb.tcp.port) echo "" ;; esac\n' > "$d/bin/getprop"
  printf '#!/bin/sh\necho "mount $*" >> "%s/calls"\n[ "${MOUNT_FAILS:-0}" = 0 ]\n' "$d" > "$d/bin/mount"
  printf '#!/bin/sh\n[ "%s" = yes ]\n' "$2" > "$d/bin/pgrep"
  printf '#!/bin/sh\n[ "%s" = yes ] && [ "${PIDOF_BROKEN:-0}" = 0 ]\n' "$2" > "$d/bin/pidof"
  cat > "$d/bin/ip" <<STUB
#!/bin/sh
echo "ip \$*" >> "$d/calls"
case "\$*" in
  *"route show table wlan0"*) [ "\${NO_GW:-0}" = 1 ] || echo "default via 192.168.15.1 dev wlan0 proto static" ;;
  *"route show table all"*) [ "\${VPN_UP:-yes}" = yes ] && printf '100.100.100.100 dev tun1 table tun1 proto static scope link\n100.100.100.100 dev tun1 table tun1_local proto static scope link\n' ;;
  *"rule show pref"*) [ "$1" = yes ] && echo "21000: from all lookup tun1 lookup wlan0 lookup main" ;;
esac
exit 0
STUB
  printf '#!/bin/sh\necho "ping $*" >> "%s/calls"\nexit 1\n' "$d" > "$d/bin/ping"
  chmod +x "$d/bin/"*; : > "$d/calls"; : > "$d/mounts"
  if [ "$1" = yes ]; then for m in var/lib/docker proc sys dev dev/pts; do echo "x $d/root/$m x rw 0 0" >> "$d/mounts"; done; fi
  if [ "$1" = yes ]; then echo "x $d/root x rw 0 0" >> "$d/mounts"; for m in sys ${OMIT_RUN:+-}run run/xtables.lock; do echo "x $d/root/$m x rw 0 0" >> "$d/mounts"; done; fi
  printf '#!/bin/sh\necho "busybox $*" >> "%s/calls"\n' "$d" > "$d/bin/bb"; chmod +x "$d/bin/bb"
  mkdir -p "$d/cg"; ROOT="$d/root" IMG="$d/docker.ext4" PROC_MOUNTS="$d/mounts" CGROUP_ROOT="$d/cg" BB=bb KEEPALIVE_INTERVAL=0.05 IP=ip PATH="$d/bin:$PATH" \
    timeout 1 sh native/docker-node "$3" >/dev/null 2>&1; echo "rc=$?" >> "$d/calls"
  sed "s#$d/root#R#g; s#$d#D#g" "$d/calls"; echo "--resolv"; cat "$d/root/etc/resolv.conf" 2>/dev/null
  echo "--subtree"; cat "$d/cg/cgroup.subtree_control" 2>/dev/null
  echo "--own-cgroup"; cat "$d/cg/docker-node/cgroup.procs" 2>/dev/null; rm -rf "$d"
}
out=$(dn_run no no up)
assert_eq "yes" "$(echo "$out" | grep -q '^mount -o loop -t ext4 D/docker.ext4 R/var/lib/docker' && echo yes)" "docker-node up mounts the loop image on a fresh boot"
assert_eq "yes" "$(echo "$out" | grep -q '^chroot R .*dockerd' && echo yes)" "docker-node up starts dockerd in the chroot on a fresh boot"
assert_eq "yes" "$(echo "$out" | grep -q '^chroot R .*sshd' && echo yes)" "docker-node up starts sshd in the chroot on a fresh boot"
assert_eq "" "$(echo "$out" | grep -E '^(setprop|stop adbd|start adbd)')" "docker-node never restarts adbd (native-provision runs it over adb)"
assert_eq $'stop cameraserver\nstop vendor.camera-provider-2-4' "$(echo "$out" | grep '^stop' | grep camera)" "docker-node up stops the camera services"
assert_eq "nameserver 192.168.15.1" "$(echo "$out" | sed -n '/^--resolv/,/^--subtree/p' | sed -n 2p)" "docker-node mount points the chroot's DNS at the Wi-Fi gateway"
out=$(dn_run yes yes up)
assert_eq "" "$(echo "$out" | grep -E '^mount|dockerd|sshd')" "docker-node up is idempotent"
assert_eq "yes" "$([ "$(dn_run no no keepalive | grep -c '^ping .*100.64.0.7')" -ge 3 ] && echo yes)" "docker-node keepalive keeps pinging after failures"
assert_eq "chcon u:object_r:vold_data_file:s0 D/docker.ext4" "$(dn_run no no mount | grep '^chcon')" "docker-node mount labels the loop image so the kernel's loop device may read it"
out=$(MOUNT_FAILS=1 dn_run no no up)
assert_eq "rc=1" "$(echo "$out" | grep '^rc=')" "docker-node up fails when a mount fails"
assert_eq "" "$(echo "$out" | grep -E 'dockerd|sshd')" "docker-node up starts nothing when a mount fails"
out=$(dn_run no no up)
assert_eq "mount --bind R R" "$(echo "$out" | grep '^mount' | head -1)" "docker-node binds the chroot onto itself before any other mount (runc needs / to be a mount point)"
assert_eq "yes" "$(echo "$out" | grep -q '^mount --rbind /sys R/sys' && echo yes)" "docker-node binds /sys recursively (netd's pinned bpf programs, cgroup v2)"
assert_eq "yes" "$(echo "$out" | grep -q '^mount --bind /system/etc/xtables.lock R/run/xtables.lock' && echo yes)" "docker-node shares Android's xtables lock with the chroot's iptables"
assert_eq "+pids" "$(echo "$out" | sed -n '/^--subtree/,/^--own-cgroup/p' | sed -n 2p)" "docker-node enables the pids controller for Docker's cgroups"
assert_eq "yes" "$(echo "$out" | grep '^chroot R ' | grep -q 'DOCKER_RAMDISK=true dockerd' && echo yes)" "docker-node starts dockerd without pivot_root (DOCKER_RAMDISK)"
assert_eq "ip rule add pref 21000 iif docker0 lookup tun1
ip rule add pref 21001 iif docker_gwbridge lookup tun1
ip rule add pref 21002 iif docker0 lookup wlan0
ip rule add pref 21003 iif docker_gwbridge lookup wlan0
ip rule add pref 21004 lookup main" "$(echo "$out" | grep '^ip rule add')" "docker-node routes Docker's bridges through the Tailscale table, then Wi-Fi, and back via main"
assert_eq "" "$(echo "$out" | grep '^ip rule' | grep -E '[0-9]+\.[0-9]+\.')" "docker-node ip rules do not name an address"
assert_eq "" "$(dn_run yes yes up | grep '^ip rule add')" "docker-node adds no ip rule that is already there"
out=$(VPN_UP=no dn_run no no up)
assert_eq "" "$(echo "$out" | grep '^ip rule add' | grep tun)" "docker-node adds no Tailscale rules before Tailscale is up"
assert_eq "yes" "$(echo "$out" | grep -q '^ip rule add pref 21002 iif docker0 lookup wlan0' && echo yes)" "docker-node still routes Docker over Wi-Fi before Tailscale is up"
assert_eq "yes" "$([ "$(dn_run no no keepalive | grep -c '^ip rule add pref 21000')" -ge 2 ] && echo yes)" "docker-node keepalive keeps re-asserting the routing rules"
# Over adb, `up` must hand back the caller's output: a keepalive that runs forever may not hold it open
up_returns() { # -> exit code of `docker-node up | cat` under a 4 s timeout (124 = the pipe was held open)
  local d rc; d=$(mktemp -d); mkdir -p "$d/bin" "$d/root/etc" "$d/cg"
  for c in mount chroot chcon stop start setprop ping; do printf '#!/bin/sh\nexit 0\n' > "$d/bin/$c"; done
  printf '#!/bin/sh\ncase "$*" in *"table wlan0"*) echo "default via 192.168.15.1 dev wlan0" ;; esac\nexit 0\n' > "$d/bin/ip"
  printf '#!/bin/sh\ncase "$1" in sys.boot_completed) echo 1 ;; esac\n' > "$d/bin/getprop"
  printf '#!/bin/sh\nexit 1\n' > "$d/bin/pidof"; cp "$d/bin/pidof" "$d/bin/pgrep"
  printf '#!/bin/sh\nexec sleep 10\n' > "$d/bin/setsid"   # the keepalive: never returns
  chmod +x "$d/bin/"*; : > "$d/mounts"
  ROOT="$d/root" IMG="$d/img" PROC_MOUNTS="$d/mounts" CGROUP_ROOT="$d/cg" IP=ip PATH="$d/bin:$PATH" \
    timeout 4 bash -c 'bash native/docker-node up | cat' >/dev/null 2>&1; rc=$?   # bash, like Android's mksh, forks a background list
  pkill -f "$d/bin" 2>/dev/null; rm -rf "$d"; echo "$rc"
}
assert_eq "0" "$(up_returns)" "docker-node up returns while its keepalive keeps running (nothing holds adb's output)"
out=$(NO_GW=1 dn_run no no up)
assert_eq "yes" "$(echo "$out" | grep -q '^chroot R .*dockerd' && echo yes)" "docker-node up still starts Docker when Wi-Fi has no gateway yet"
assert_eq "nameserver 192.168.15.1" "$(dn_run no no keepalive | sed -n '/^--resolv/,/^--subtree/p' | sed -n 2p)" "docker-node keepalive refreshes the chroot's DNS (the phone may move to another Wi-Fi)"
assert_eq "" "$(PIDOF_BROKEN=1 dn_run yes yes up | grep -E 'dockerd|sshd')" "docker-node finds running daemons by process name (pidof misses OpenSSH's retitled listener)"
out=$(dn_run no no up)
assert_eq "yes" "$(echo "$out" | grep -q '^mount -t tmpfs -o mode=755,nosuid,nodev tmpfs R/run' && echo yes)" "docker-node puts the chroot's /run on tmpfs (no stale pid files after a crash)"
assert_eq "yes" "$(echo "$out" | grep -A1 '^mount --bind R R$' | grep -q '^busybox mount --make-slave R$' && echo yes)" "docker-node makes the chroot's self-bind a slave (its submounts must not spread into /data)"
assert_eq "yes" "$(echo "$out" | grep -A1 '^mount -o bind /dev R/dev$' | grep -q '^busybox mount --make-slave R/dev$' && echo yes)" "docker-node makes the chroot's /dev a slave (its devpts must not land on Android's /dev/pts)"
assert_eq "yes" "$(echo "$out" | grep -A1 '^mount --rbind /sys R/sys$' | grep -q '^busybox mount --make-rslave R/sys$' && echo yes)" "docker-node makes the chroot's /sys a recursive slave"
assert_eq "yes" "$(echo "$out" | sed -n '/^--own-cgroup/,$p' | sed -n 2p | grep -qE '^[0-9]+$' && echo yes)" "docker-node up moves itself into its own cgroup (an adbd restart kills adbd's cgroup)"
assert_eq "" "$(OMIT_RUN=1 dn_run yes yes up | grep 'tmpfs')" "docker-node never mounts a tmpfs /run under a running dockerd (it would hide docker.sock)"
