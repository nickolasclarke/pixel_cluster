# shellcheck shell=bash disable=SC2016  # stub bodies are single-quoted on purpose: they expand inside the stub
# ensure-swap: a swap file on the guest's persistent disk, below Podroid's zram in priority, kept across
# reboots by fstab + OpenRC's swap service. External commands are stubbed on PATH and log their calls.
es_run() { # <setup: fresh|existing|inactive> [size-MB] -> prints the stub call log, then the fstab
  local d; d=$(mktemp -d); mkdir "$d/bin"
  for c in mkswap swapon rc-update; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$c" "$d" > "$d/bin/$c"; done
  printf '#!/bin/sh\necho "fallocate $*" >> "%s/calls"; eval "f=\\${$#}"; : > "$f"\n' "$d" > "$d/bin/fallocate"
  chmod +x "$d/bin/"*; : > "$d/calls"; : > "$d/fstab"; : > "$d/swaps"
  case "$1" in
    existing) : > "$d/swapfile"; echo "$d/swapfile none swap sw,pri=10 0 0" > "$d/fstab"; echo "$d/swapfile file 4194300 0 10" > "$d/swaps" ;;
    inactive) : > "$d/swapfile"; echo "$d/swapfile none swap sw,pri=10 0 0" > "$d/fstab" ;;
  esac
  SWAPFILE="$d/swapfile" FSTAB="$d/fstab" PROC_SWAPS="$d/swaps" PATH="$d/bin:$PATH" guest/ensure-swap ${2:+"$2"} >/dev/null 2>&1
  sed "s#$d#D#g" "$d/calls"; echo "--fstab"; sed "s#$d#D#g" "$d/fstab"; rm -rf "$d"
}
out=$(es_run fresh)
assert_eq "fallocate -l 4096M D/swapfile" "$(echo "$out" | grep '^fallocate')" "ensure-swap creates a 4 GB file by default"
assert_eq "mkswap D/swapfile" "$(echo "$out" | grep '^mkswap')" "ensure-swap formats a new swap file"
assert_eq "D/swapfile none swap sw,pri=10 0 0" "$(echo "$out" | sed -n '/^--fstab/,$p' | tail -n +2)" "ensure-swap adds one fstab line below zram's priority (100)"
assert_eq "rc-update -q add swap boot" "$(echo "$out" | grep '^rc-update')" "ensure-swap enables OpenRC's swap service at boot"
assert_eq "swapon -p 10 D/swapfile" "$(echo "$out" | grep '^swapon')" "ensure-swap turns the new file on at priority 10"
assert_eq "fallocate -l 2048M D/swapfile" "$(es_run fresh 2048 | grep '^fallocate')" "ensure-swap takes the size in MB as its argument"
out=$(es_run existing)
assert_eq "" "$(echo "$out" | grep -E '^(fallocate|mkswap|swapon)')" "ensure-swap leaves an active swap file alone"
assert_eq "1" "$(echo "$out" | sed -n '/^--fstab/,$p' | grep -c swapfile)" "ensure-swap keeps a single fstab line on re-runs"
out=$(es_run inactive)
assert_eq "swapon -p 10 D/swapfile" "$(echo "$out" | grep -E '^(fallocate|mkswap|swapon)')" "ensure-swap only turns on an existing but inactive swap file"
