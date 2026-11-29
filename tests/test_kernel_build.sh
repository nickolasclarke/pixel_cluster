# shellcheck shell=bash disable=SC2016  # stub bodies are single-quoted on purpose: they expand inside the stub
# kernel-build: refuses a base boot.img from another commit, refuses a fragment option Kconfig dropped,
# and otherwise repacks the base image with the new kernel. make and the mkbootimg tools are stubs that
# log their calls; the kernel source is a throwaway git repo.
kb_run() { # <base kernel matches: yes|no> <fragment text> <.config the stub make writes> → call log, then "rc=<exit>"
  local d sha ver rc; d=$(mktemp -d); mkdir -p "$d/bin" "$d/mkb" "$d/src"
  git -C "$d/src" init -q && git -C "$d/src" -c user.email=t@t -c user.name=t commit -q --allow-empty -m t
  sha=$(git -C "$d/src" rev-parse HEAD); [ "$1" = yes ] && ver="-g${sha:0:12}" || ver="-g000000000000"
  printf '%s\n' "$2" > "$d/frag"; printf '%s\n' "$3" > "$d/config"
  cat > "$d/mkb/unpack_bootimg.py" <<STUB
import sys
out = sys.argv[sys.argv.index("--out") + 1]
open(out + "/kernel", "w").write("Linux version %s (%s)\0junk\0Linux version 4.19.325-cip136-st20-perf$ver (root@x) #1 junk")
open("$d/calls", "a").write("unpack_bootimg\n")
print("--header_version 2 --kernel " + out + "/kernel --cmdline 'console=x'")
STUB
  cat > "$d/mkb/mkbootimg.py" <<STUB
import sys
open("$d/calls", "a").write("mkbootimg " + " ".join(sys.argv[1:]) + "\n")
open(sys.argv[sys.argv.index("--output") + 1], "w").write("img")
STUB
  cat > "$d/bin/make" <<STUB
#!/bin/bash
echo "make \$*" >> "$d/calls"
o=\$(printf '%s\n' "\$@" | sed -n 's/^O=//p')
case "\$*" in *defconfig*) mkdir -p "\$o"; cp "$d/config" "\$o/.config" ;; esac
case " \$* " in *" Image "*) mkdir -p "\$o/arch/arm64/boot"; echo k > "\$o/arch/arm64/boot/Image" ;; esac
exit 0
STUB
  chmod +x "$d/bin/make"; : > "$d/calls"
  MKBOOTIMG_DIR="$d/mkb" CLANG_DIR="$d/clang" HOSTTOOLS_DIR="$d/host" LOG_FILE="$d/log" PATH="$d/bin:$PATH" \
    bin/kernel-build --fragment "$d/frag" "$d/src" "$d/base.img" "$d/out" >/dev/null 2>&1; rc=$?
  sed "s#$d#D#g" "$d/calls"; echo "rc=$rc"; rm -rf "$d"
}
out=$(kb_run no 'CONFIG_TUN=y' 'CONFIG_TUN=y')
assert_eq "rc=1" "$(echo "$out" | tail -1)" "kernel-build refuses a base boot.img built from another commit"
assert_eq "" "$(echo "$out" | grep -E '^(make|mkbootimg)')" "kernel-build does not build or repack against the wrong base"
out=$(kb_run yes 'CONFIG_VXLAN=y' '# CONFIG_VXLAN is not set')
assert_eq "rc=1" "$(echo "$out" | tail -1)" "kernel-build fails when a fragment option did not land"
assert_eq "" "$(echo "$out" | grep '^mkbootimg')" "kernel-build does not repack a kernel missing a fragment option"
out=$(kb_run yes 'CONFIG_TUN=y' 'CONFIG_TUN=y')
assert_eq "rc=0" "$(echo "$out" | tail -1)" "kernel-build succeeds when the base matches and every option landed"
assert_eq "yes" "$(echo "$out" | grep '^mkbootimg' | grep -q -- '--kernel D/out/obj/arch/arm64/boot/Image --output D/out/boot.img' && echo yes)" "kernel-build repacks the base image with the new kernel"
