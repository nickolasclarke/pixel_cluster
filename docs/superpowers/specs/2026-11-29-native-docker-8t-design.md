# Native Docker on the OnePlus 8T: a custom LineageOS kernel

Design, 2026-11-29. Choices marked "Nick" were made by Nick in conversation. Tracks issue #3.

## Intent

The 8T is in the cluster as an emulated Podroid node. With no pKVM, Podroid translates every guest
instruction in software, which throws away about 80% of the phone's CPU and 95% of its memory bandwidth.
Run natively, the 8T is faster than the Pixel 7's AVF guest: 1178 vs 968 sysbench events/s on one thread,
4208 vs 2622 on four. The goal is to run Docker directly on the phone's own kernel and register that as a
Dokploy server, retiring Podroid on this phone. The same approach should later carry over to the 9RT once
it runs LineageOS. That is a separate kernel tree and a separate piece of work.

## Goals

- Dokploy validates a native 8T server (`traefik.enabled`, swarm and `dokploy-network` installed) and a
  deployment runs on it and answers over the tailnet.
- After a phone reboot, with nobody touching it, Docker, sshd and the Dokploy services come back.
- Rebuilding the kernel for a new LineageOS build is one scripted command plus a deliberate flash.
- The phone keeps working as a phone-shaped appliance: Wi-Fi, Bluetooth audio (Spotify to a speaker is a
  possible second job) and adb.

## Non-goals

- The 9RT (different SoC and kernel tree, sm8350, and not yet on LineageOS).
- Upstreaming anything, GKI, or kernel tuning beyond the container options.
- Automatic rebuilds per LineageOS nightly (Nick: updates are frozen and deliberate).
- Running Podroid and the native Docker side by side long term.

## Anti-goals

- A hard brick, or a phone that needs USB plus a human after every reboot.
- Breaking Wi-Fi, Bluetooth or adb in exchange for Docker.
- Secrets in the repo: the Dokploy key, headscale keys and API tokens stay where they are today.

## Facts (verified 2026-11-29)

- Phone: KB2000, LineageOS `24.0-20261106-NIGHTLY-kebab` (Android 17, SDK 37), active slot `_b`,
  bootloader unlocked, SELinux enforcing, `/data` is **f2fs**, Rooted debugging on (adb root works).
  Updater disabled (`pm disable-user org.lineageos.updater`), so the phone stays on 20261106.
- Running kernel: `4.19.325-cip136-st20-perf-g078365e5318d`, source
  `LineageOS/android_kernel_oneplus_sm8250` commit `078365e5318de0a30a41f9707070b610bcd20f13`, built with
  AOSP clang `r596125` (clang 22.0.2, `LLVM=1 LLVM_IAS=1`). That clang is at AOSP tag
  `android-17.0.0_r1`, `platform/prebuilts/clang/host/linux-x86/clang-r596125`.
- Build config (sm8250-common `BoardConfigCommon.mk`): `TARGET_KERNEL_CONFIG := vendor/kona-perf_defconfig
  vendor/oplus.config`, `BOARD_KERNEL_IMAGE_NAME := Image`, boot header v2, kernel page size 4096,
  `BOARD_INCLUDE_DTB_IN_BOOTIMG := true`, separate dtbo partition, LZ4 ramdisk.
- Missing from the running kernel's `/proc/config.gz`: `PID_NS`, `IPC_NS` (needs `SYSVIPC` or
  `POSIX_MQUEUE`), `USER_NS`, `CGROUP_PIDS`, `CGROUP_DEVICE`, `NETFILTER_XT_MATCH_ADDRTYPE`,
  `BRIDGE_NETFILTER`, `VXLAN`, `IP_VS`. Present: `NAMESPACES`, `UTS_NS`, `NET_NS`, cgroups v1 and v2,
  `MEMCG`, `CPUSETS`, `OVERLAY_FS`, `VETH`, `BRIDGE`, NAT and masquerade, `TUN`, `SECCOMP`.
- No prebuilt kernel fits. Dreamworld (from the LineageOS tree) has everything above except `VXLAN` and
  `IP_VS`, and is not verified on 24.0. Podroid's UML backend also lacks VXLAN. Details are on issue #3.
- Backups of the running build's boot, dtbo and vbmeta images, with sha256s, are in
  `~/kernel-work/backup-8t/`. The kernel source, clang, LineageOS `mkbootimg` (branch lineage-23.0) and
  moby's `check-config.sh` are in `~/kernel-work/`.

## Approaches considered

1. **LineageOS's own kernel source at the running build's commit, plus a config fragment.** Chosen
   (Nick). Smallest change against exactly what is running, so the only new variable is the options
   themselves.
2. **Fork Dreamworld.** It already has most options plus a cgroup-prefix patch from Droidspaces, but it
   carries other changes, targets other ROMs and still lacks VXLAN. Kept as a source to cherry-pick from
   (the cgroup patch) if approach 1 hits that problem.
3. **Stay emulated (QEMU or UML).** About 5x slower, and UML cannot run Dokploy at all. Rejected.

Root and boot hook: **Magisk** (Nick) patches the boot image's ramdisk and runs scripts from
`/data/adb/service.d` at boot, with no kernel changes. KernelSU would mean more kernel patching. Rejected.

Updates: **frozen; rebuild deliberately** (Nick) rather than rebuild per nightly.

## Design

### 1. Kernel build (repo: `kernel/` and `bin/kernel-build`)

- `kernel/docker.config`: a fragment that turns on the missing options, plus `BRIDGE_VLAN_FILTERING`,
  `IP_VS_NFCT`, `IP_VS_PROTO_TCP`, `IP_VS_PROTO_UDP`, `IP_VS_RR`, `NETFILTER_XT_MATCH_IPVS` and whatever
  `check-config.sh` still flags as required for Docker, swarm and overlay networking.
- `bin/kernel-build <kernel-src> <base-boot.img> <out-dir>`: builds with the pinned clang and
  `vendor/kona-perf_defconfig vendor/oplus.config` plus `kernel/docker.config`. It checks that every
  requested option ended up `=y` (Kconfig silently drops options whose dependencies are unmet), runs
  `check-config.sh` on the result, then unpacks the base boot.img and repacks it with the new `Image`.
  The repack keeps the base image's ramdisk, cmdline, OS version and patch level, and its dtb, since the
  device tree is unchanged.
- Step zero is building **the unmodified config** and confirming it boots and matches the running
  kernel's behaviour. That proves the toolchain and repack before any option changes.

### 2. Testing a kernel without risking the phone

- Every new image is tried with `fastboot boot <image>` first, which leaves flash untouched. Whether the
  8T's bootloader allows `fastboot boot` is unverified and is the first thing to check. If it does not,
  flash the active slot's boot with the known-good backup ready, plus the step to restore it.
- Pass criteria before flashing: the phone boots to Android, Wi-Fi and Bluetooth work, `adb` works,
  `/proc/config.gz` shows the new options, and the Android Tailscale node comes up.

### 3. Root and boot hook

- Magisk from its official GitHub release, with the checksum or signature checked as far as the release
  allows. It patches the boot image that `kernel-build` produced. Flash that patched image.
- `/data/adb/service.d/docker-node.sh`, shipped from the repo, starts the userspace below once boot
  completes. It also stops `cameraserver` and `vendor.camera-provider-2-4` (Nick: camera not needed).

### 4. Userspace: an Alpine chroot

- Alpine aarch64 minirootfs (checksum-verified) under `/data/docker-node/`, with `docker`, `containerd`,
  `runc`, `iptables` (legacy backend, to match the Android kernel's xtables), `openssh-server`, `bash` and
  `curl`. Use mirrors.aliyun.com, as in the guests.
- **Docker's storage goes on an ext4 loop image** (sparse file on `/data`, e.g. 64 GB), mounted at the
  chroot's `/var/lib/docker`, because `/data` is f2fs and overlay2 on f2fs is not something to bet on.
- Mounts: proc, sys, dev and devpts into the chroot. Cgroups: give Docker the v1 controllers it needs
  without disturbing Android's own hierarchies (Android mounts cpuset with `noprefix` and memcg at
  `/dev/memcg`). **This is the largest unknown.** If Docker cannot use Android's hierarchies, the fallback
  is Droidspaces' cgroup-prefix patch in the kernel (approach 2's source).
- Networking: Docker's bridge and NAT must coexist with Android's netd, which uses policy routing per
  network and its own iptables chains. Expect to add an `ip rule` so docker0 traffic finds a route out of
  Wi-Fi. Find the minimal rule by experiment and keep it in the boot script.
- sshd for Dokploy on port 2222, key-only, with the same keys as the guests (Dokploy's `pixel_6` key and the
  operator key).

### 5. Tailnet and Dokploy

- **No tailscaled in the chroot.** The chroot shares Android's network namespace, so sshd on 2222 and any
  published ports are reachable at the **Android Tailscale node's** address (`oneplus-8t`, 100.64.0.8),
  as adb over the tailnet already is. That means one node instead of two, and no second TUN fighting
  Android's VPN routing.
- The DO box reaches a phone only on a direct path that the phone opens (the guest keepalive story). The
  boot script runs the equivalent keepalive: ping 100.64.0.7 through the Android VPN every 20 s, from
  the chroot.
- Why the Android node can carry this: the 8T has no screen lock (`locksettings get-disabled` is `true`
  and no credential is stored), so the Tailscale app starts at boot without an unlock. Always-on VPN
  brought the Pixel 7's Android node back in 43 s in the 2026-11-07 reboot test.
- **Unproven, so tested first (spike 0, before any kernel work):** whether the DO box can ssh to
  `100.64.0.8:2222`, given that the Android node homes on the cn relay and a plain ICMP keepalive (not
  `tailscale ping`) must open the direct path. Method:
  1. Run a stock-kernel chroot with sshd on 2222 under adb root, plus the ICMP keepalive.
  2. Add a temporary Dokploy server record pointing at it and run `server.validate`.
  3. Repeat after a real phone reboot.
- **Fallback if spike 0 fails (my call):** run tailscaled in the chroot with
  `--tun=userspace-networking`. It needs no second TUN, so it cannot fight Android's VPN routing.
  - It becomes its own node, `oneplus-8t-native`, and inbound tailnet connections are proxied to the
    chroot's local listeners.
  - It keeps its path open with `tailscale ping`, exactly as the guests do.
  - The Dokploy record then points at that node's IP.
- Dokploy: a new server record `oneplus-8t-native` (ip 100.64.0.8, port 2222, root, key `pixel_6`), then
  `server.setup`, validate, and the nginx smoke test on a published port.
- Retire Podroid on the 8T only after the native server passes a soak: stop the VM, keep the app until a
  week of clean soak, then remove it and its Dokploy record.
- **The soak gate (my call):** seven days of `bin/phone-soak` on the native node. Passing means:
  - guest-ssh and Dokploy-validate success at least as good as the Pixels over the same days
  - no outage longer than 15 minutes that needed a human
  - at least one unattended phone reboot that came back by itself

### 6. Repo and process

- New code follows the repo's style: bash with `--help`, terse output, a named log, unit tests with stubs
  in `tests/`, and shellcheck clean. The boot script is unit-testable like `guest/tailnet-keepalive`.
- **Scope includes the existing tooling (my call),** so the native node is first-class and the soak gate
  can be measured:
  - The chroot setup is an idempotent script, a native path in `bin/phone-provision` or a sibling
    `bin/native-provision`, not manual steps. The 9RT can then reuse it.
  - `pins/phones` gains a node-kind column (`podroid` | `native`).
  - `bin/phone-status` and `bin/phone-soak` handle a native node. They name it from `pins/phones`, not
    by stripping `-podroid`. They ssh to the chroot on 2222. They skip the Podroid watchdog and VM
    checks.
- The runbook gets the update procedure:
  1. Pick a LineageOS build and record its `build-manifest.xml` kernel commit.
  2. Sideload or re-enable the updater.
  3. Rebuild with `bin/kernel-build` at that commit.
  4. `fastboot boot`, check, flash, Magisk patch.
- Issue #3 is updated as milestones land.

## Left to the builder

- The exact Kconfig dependency chain for `IPC_NS`, `VXLAN` and `IP_VS` on this tree, and whether LTO or
  CFI needs anything for the added code.
- How the repack is done (`mkbootimg`'s `unpack_bootimg` and `mkbootimg` vs `magiskboot`), as long as
  the result boots and keeps the base image's ramdisk and dtb.
- Loop-image size and location, chroot layout, and the exact cgroup mounts and `ip rule`s, found by
  experiment and written down.
- Whether `oneplus-8t-native` replaces the Podroid record or sits beside it during the soak (my call: beside).
