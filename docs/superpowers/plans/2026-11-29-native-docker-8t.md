# Native Docker on the OnePlus 8T Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run Docker on the 8T's own LineageOS kernel, started at boot by a Magisk hook. Register it with
Dokploy as `oneplus-8t-native`, and retire Podroid on that phone after a 7-day soak.

**Architecture:** LineageOS's kernel source at the running build's commit, plus a `kernel/docker.config`
fragment. The kernel is built with the pinned AOSP clang and repacked into the running build's boot.img,
tried with `fastboot boot`, then patched by Magisk and flashed. An Alpine chroot on `/data` holds
dockerd, containerd and sshd, with Docker's storage on an ext4 loop image. A Magisk `service.d` script
brings it all up at boot. Dokploy reaches sshd on 2222 through the phone's Android Tailscale node
(`oneplus-8t`, 100.64.0.8).

**Tech Stack:** bash (repo style: `set -euo pipefail`, `--help`, `bin/lib.sh`, tests in `tests/` run by
`tests/run.sh`), LineageOS kernel 4.19 with clang `r596125`, LineageOS `mkbootimg`/`unpack_bootimg`,
Magisk, Alpine aarch64, Dokploy REST API.

**Spec:** `docs/superpowers/specs/2026-11-29-native-docker-8t-design.md`

## Global Constraints

- Phone: KB2000 serial `ff254ff7`, adb `192.168.15.165:5555` or `100.64.0.8:5555`, active slot `_b`,
  LineageOS `24.0-20261106-NIGHTLY-kebab`, updater disabled. Do not re-enable it or update the phone in this plan.
- Kernel source: `~/kernel-work/src/android_kernel_oneplus_sm8250` at
  `078365e5318de0a30a41f9707070b610bcd20f13`. Clang: `~/kernel-work/toolchain/clang-r596125` (AOSP tag
  `android-17.0.0_r1`). Make flags: `ARCH=arm64 LLVM=1 LLVM_IAS=1`. Configs: `vendor/kona-perf_defconfig
  vendor/oplus.config`, plus `kernel/docker.config` from Task 3 on.
- Boot image: header v2, kernel `Image` (uncompressed), page size 4096, dtb inside boot.img, dtbo untouched.
  Base image: `~/kernel-work/backup-8t/boot_b-20261106.img` (sha256 `75aad39c…71af1`).
- Every new boot image is tried with `fastboot boot` before any flash. Restore path:
  `fastboot flash boot_b ~/kernel-work/backup-8t/boot_b-20261106.img`. fastboot is
  `~/phone-images/tools/platform-tools/fastboot`.
- Names: Dokploy server `oneplus-8t-native`, ip `100.64.0.8`, port `2222`, user `root`, ssh key id
  `46etDVagTkjFQka2nEbhV`. The Podroid record `oneplus-8t-podroid` (`8mSnrG8CWIsLULZ_PjCyn`) stays until Task 10.
- Packages from `https://mirrors.aliyun.com/alpine/`. No secrets in the repo.
- Soak gate: 7 days of `bin/phone-soak`. ssh and Dokploy-validate success at least the Pixels' over the
  same days, no outage longer than 15 minutes that needed a human, and at least one unattended reboot recovered.

## Review Focus

1. **Boot before the VPN is up:** service.d runs before the Tailscale app reconnects. The keepalive must
   keep retrying and not exit (tested in Task 6).
2. **Running the boot script twice** (boot plus a manual re-run): no double mounts, no second dockerd, no
   duplicate `ip rule` (tested in Task 6).
3. **Re-running provisioning on a phone that already has a Docker image:** the loop image is never
   re-created or reformatted, because that loses every container (tested in Task 7).
4. **Building against the wrong base:** a kernel from a different commit than the base boot.img's
   kernel must be refused before repacking (tested in Task 2).
5. **Wi-Fi changes subnet:** the NAT/`ip rule` setup must refer to interface names or table lookups, not
   the current LAN address, so docker0 traffic still leaves after the phone moves networks (tested in Task 6).

---

### Task 1: Spike 0 — can the Dokploy box ssh to a chroot through the Android node?

No repo code except the runbook note. This decides between the design's main path and its fallback.

**Files:**
- Modify: `docs/runbook.md` (append the result to the 8T section)

**Interfaces:**
- Produces: a recorded decision, `android-node` or `fallback`. Tasks 6–9 assume `android-node`. On
  `fallback`, stop after this task and revise Tasks 6–9 for tailscaled `--tun=userspace-networking` in
  the chroot, as the spec's fallback says.

- [ ] **Step 1:** Under `adb root`, unpack an Alpine aarch64 minirootfs (from the aliyun mirror,
  sha256 checked against the `.sha256` file next to it) into `/data/local/tmp/spike0`. Mount proc, sys
  and dev into it, then `apk add openssh-server`. Put the operator key and the Dokploy `pixel_6` public
  key in `/root/.ssh/authorized_keys`. Start `/usr/sbin/sshd -p 2222` with `PasswordAuthentication no`.
- [ ] **Step 2:** From the laptop run `ssh -p 2222 root@100.64.0.8 true`. Expected: exit 0.
- [ ] **Step 3:** From the chroot, start the keepalive: `while :; do ping -c 1 -W 5 100.64.0.7; sleep 20; done`.
- [ ] **Step 4:** Create a temporary Dokploy server record `oneplus-8t-spike0` (ip 100.64.0.8, port
  2222, root, key `46etDVagTkjFQka2nEbhV`) and call `GET /api/server.validate?serverId=…` every 5
  minutes for 30 minutes. Pass: every call returns HTTP 200, meaning Dokploy reached sshd; "docker not
  installed" in the body is fine. Fail: any 5xx or timeout.
- [ ] **Step 5:** Stop the keepalive and repeat the calls for 15 minutes. Record whether reachability
  depends on it.
- [ ] **Step 6:** Delete the temporary Dokploy record, kill sshd, unmount, and remove `/data/local/tmp/spike0`.
- [ ] **Step 7:** Append the results and the decision to the runbook's 8T section, then commit:
  `docs: spike 0, Dokploy reaches the 8T's Android node (or not)`.

### Task 2: Kernel build helpers in `bin/lib.sh`

**Files:**
- Modify: `bin/lib.sh` (append)
- Test: `tests/test_lib.sh` (append)

**Interfaces:**
- Produces:
  - `config_missing <fragment-file> <dotconfig-file>`: prints the `CONFIG_*` names the fragment sets
    `=y` that are not `=y` in the built `.config`, one per line, in fragment order. Empty output means
    complete.
  - `kernel_matches_base <kernel-version-string> <source-sha>`: prints `yes` if the string contains
    `-g` followed by the sha's first 12 characters, else `no`.

- [ ] **Step 1: Write the failing tests** in `tests/test_lib.sh`:
  - `config_missing` gives `""` when the fragment `CONFIG_VXLAN=y` meets a `.config` with `CONFIG_VXLAN=y`.
  - It gives `"CONFIG_VXLAN"` when the `.config` has `# CONFIG_VXLAN is not set`.
  - It gives `"CONFIG_IP_VS"` when the `.config` lacks the line entirely.
  - Comment and blank lines in the fragment are ignored: a fragment of `# note`, an empty line and
    `CONFIG_TUN=y` against `CONFIG_TUN=y` gives `""`.
  - `kernel_matches_base "Linux version 4.19.325-cip136-st20-perf-g078365e5318d (root@x) …" 078365e5318de0a30a41f9707070b610bcd20f13` gives `yes`.
  - The same string against `9a15643e7397578ccbc356a20e9cc25c02e114f6` gives `no`.
- [ ] **Step 2:** Run `tests/run.sh`. Expected: the new assertions FAIL ("command not found").
- [ ] **Step 3:** Implement both functions in `bin/lib.sh`, in the style of the existing helpers (comment
  line with arguments and result).
- [ ] **Step 4:** Run `tests/run.sh` and shellcheck. Expected: `failures: 0`, and shellcheck clean.
- [ ] **Step 5:** Commit: `lib: config_missing and kernel_matches_base for the kernel build`.

### Task 3: `bin/kernel-build`, proven with the unmodified config

**Files:**
- Create: `bin/kernel-build`, `kernel/docker.config` (the fragment, an empty file in this task)
- Modify: `README.md` (Commands table: one row for `bin/kernel-build`)

**Interfaces:**
- Consumes: `config_missing`, `kernel_matches_base` (Task 2).
- Produces: `bin/kernel-build [--fragment <file>] <kernel-src> <base-boot.img> <out-dir>`, which writes
  `<out-dir>/boot.img` and `<out-dir>/.config`. It exits non-zero, before repacking, if
  `kernel_matches_base` says `no` or `config_missing` prints anything.

- [ ] **Step 1:** Write `bin/kernel-build`, following the repo's script conventions:
  1. Read the base image's kernel version with `unpack_bootimg --boot_img <base> --out <tmp>
     --format=mkbootimg`, then `strings <tmp>/kernel | grep -m1 'Linux version'`. Check it with
     `kernel_matches_base` against `git -C <src> rev-parse HEAD`.
  2. `make O=<out>/obj` with the Global Constraints flags, `vendor/kona-perf_defconfig
     vendor/oplus.config` and the fragment, then `make -j$(nproc) Image`. Clang's `bin/` goes first on
     PATH.
  3. Check `config_missing <fragment> <out>/obj/.config`.
  4. Repack: `mkbootimg <args printed by unpack_bootimg --format=mkbootimg> --kernel
     <out>/obj/arch/arm64/boot/Image --output <out>/boot.img`.
- [ ] **Step 2:** Run `bin/kernel-build ~/kernel-work/src/android_kernel_oneplus_sm8250
  ~/kernel-work/backup-8t/boot_b-20261106.img ~/kernel-work/out-stock`. Expected: exit 0 and a `boot.img`.
- [ ] **Step 3:** Unpack the stock build's `boot.img` and the base image. Expected: identical ramdisk,
  dtb, cmdline, `os_version` and `os_patch_level`; only the kernel differs.
- [ ] **Step 4:** Reboot to the bootloader (`adb reboot bootloader`), then run
  `fastboot boot ~/kernel-work/out-stock/boot.img`. Record whether the bootloader allows `fastboot boot`.
  If it refuses, stop and bring the alternative (flash plus restore) to Nick before going further. Pass:
  Android boots, `uname -r` ends in `-g078365e5318d`, Wi-Fi joins `clarke`, Bluetooth turns on, and adb
  works.
- [ ] **Step 5:** Reboot normally. The flashed stock kernel comes back, since nothing was written.
- [ ] **Step 6:** Commit `bin/kernel-build`, `kernel/docker.config` and the README row:
  `kernel-build: build the LineageOS kernel with a fragment and repack the running boot.img`.

### Task 4: The Docker kernel

**Files:**
- Modify: `kernel/docker.config`

**Interfaces:**
- Produces: `~/kernel-work/out-docker/boot.img`, a booting kernel with every option in `kernel/docker.config`.

- [ ] **Step 1:** Fill `kernel/docker.config` with `CONFIG_*=y` for these options:
  - namespaces: `SYSVIPC`, `POSIX_MQUEUE`, `PID_NS`, `IPC_NS`, `USER_NS`
  - cgroups: `CGROUP_PIDS`, `CGROUP_DEVICE`
  - netfilter and bridging: `NETFILTER_XT_MATCH_ADDRTYPE`, `BRIDGE_NETFILTER`, `BRIDGE_VLAN_FILTERING`
  - overlay networking: `VXLAN`
  - IPVS: `IP_VS`, `IP_VS_NFCT`, `IP_VS_PROTO_TCP`, `IP_VS_PROTO_UDP`, `IP_VS_RR`, `NETFILTER_XT_MATCH_IPVS`

  Add a header comment naming issue #3.
- [ ] **Step 2:** Run `bin/kernel-build --fragment kernel/docker.config … ~/kernel-work/out-docker`.
  Expected: exit 0. If `config_missing` lists options, add the Kconfig dependencies they need to the
  fragment, one line each with a comment saying which option needs it, then re-run.
- [ ] **Step 3:** Run `~/kernel-work/tools/check-config.sh ~/kernel-work/out-docker/obj/.config`.
  Expected: every "Generally Necessary" item and the overlay network driver items are `enabled`. Add any
  that are missing to the fragment and repeat step 2.
- [ ] **Step 4:** `fastboot boot ~/kernel-work/out-docker/boot.img`. Pass: the Task 3 step 4 criteria, plus
  `zcat /proc/config.gz` shows every fragment option `=y`, and the `oneplus-8t` Tailscale node comes
  online.
- [ ] **Step 5:** Reboot back to the stock kernel and commit:
  `kernel: docker.config fragment (namespaces, cgroups, VXLAN, IPVS) boots on the 8T`.

### Task 5: Magisk on the Docker kernel, flashed

**Files:**
- Modify: `docs/runbook.md` (8T section: Magisk version and checksum, flash and restore commands)

**Interfaces:**
- Produces: the 8T booting the Magisk-patched Docker kernel from `boot_b`. Root shell via
  `adb shell su -c`. Magisk runs `/data/adb/service.d/*.sh` at boot.

- [ ] **Step 1:** Download the latest Magisk APK from `github.com/topjohnwu/Magisk/releases`, using the
  digest from the GitHub release API, as `bin/apk-fetch` does for Podroid. Then `adb install` it.
- [ ] **Step 2:** Push `~/kernel-work/out-docker/boot.img` to the phone. Patch it in the Magisk app
  ("Install > Select and patch a file", driven over adb with uiautomator, as in the runbook's wizard
  sections), then pull the patched image to `~/kernel-work/out-docker/boot-magisk.img`.
- [ ] **Step 3:** `fastboot boot boot-magisk.img`. Pass: the Task 4 step 4 criteria. Also
  `adb shell su -c id` prints `uid=0` after granting the shell uid in Magisk's superuser list once.
- [ ] **Step 4:** `fastboot flash boot_b ~/kernel-work/out-docker/boot-magisk.img`, then `fastboot reboot`.
  Pass: the same checks after a normal boot.
- [ ] **Step 5:** Drop a test script `/data/adb/service.d/hello.sh` that runs
  `date > /data/local/tmp/service-d-ran`. Reboot. Expected: the file exists. Then remove the script.
- [ ] **Step 6:** Commit the runbook notes: `docs: Magisk on the 8T's Docker kernel, flash and restore`.

### Task 6: `native/docker-node`, the boot script

**Files:**
- Create: `native/docker-node`, installed to `/data/adb/service.d/docker-node.sh`
- Test: `tests/test_docker_node.sh`
- Modify: `docs/runbook.md` (the cgroup mounts and `ip rule`s found in step 1, with why)

**Interfaces:**
- Consumes: the chroot layout from Task 7. That task's layout constants are defined here and read by Task 7.
- Produces: `native/docker-node [up|keepalive]`.
  - `up` is idempotent and does, in order:
    1. Waits for `sys.boot_completed=1`.
    2. Stops `cameraserver` and `vendor.camera-provider-2-4`.
    3. Runs `setprop service.adb.tcp.port 5555` and restarts adbd, so network adb survives reboots
       (issue #1).
    4. Mounts the loop image at `$ROOT/var/lib/docker`, and proc, sys, dev, devpts and the cgroups
       into `$ROOT`.
    5. Adds the `ip rule`s.
    6. Starts `dockerd` and `sshd -p 2222` in the chroot if not running.
    7. Starts `keepalive` in the background.
  - `keepalive` pings `100.64.0.7` every 20 s, forever.
  - Env overrides for tests: `ROOT` (default `/data/docker-node/root`), `IMG` (default
    `/data/docker-node/docker.ext4`), `PROC_MOUNTS`, `KEEPALIVE_INTERVAL`.

- [ ] **Step 1: Experiment by hand** (needs the Task 5 phone and the Task 7 chroot built by hand once).
  Find the minimal cgroup mounts that let `docker run --rm alpine true` and `docker swarm init` work
  without breaking Android. Android's cpuset is mounted `noprefix` and memcg is at `/dev/memcg`. Also
  find the `ip rule` that lets docker0 traffic leave over Wi-Fi. If Docker cannot work with Android's
  cpuset hierarchy, stop and bring the Droidspaces cgroup-prefix patch to Nick as a kernel change.
  Record the exact commands in the runbook.
- [ ] **Step 2: Write the failing tests** in `tests/test_docker_node.sh`, with stubbed
  `mount`/`chroot`/`ip`/`setprop`/`stop`/`getprop`/`pidof`/`ping` that log calls, in the style of
  `tests/test_tailnet_keepalive.sh`:
  - "docker-node up mounts the loop image and starts dockerd and sshd on a fresh boot": the log contains
    `mount -o loop` of `$IMG` and `chroot $ROOT … dockerd` and `… sshd -p 2222`.
  - "docker-node up turns on network adb at boot": the log contains `setprop service.adb.tcp.port 5555`.
  - "docker-node up stops the camera services": the log has `stop cameraserver` and `stop vendor.camera-provider-2-4`.
  - "docker-node up is idempotent": with `$PROC_MOUNTS` already listing the mounts and `pidof` finding
    dockerd and sshd, the log has no `mount`, no `dockerd`, no `sshd` and no `ip rule add`.
  - "docker-node ip rules do not name an address": no logged `ip rule` line contains a `192.168.` or
    `10.` source address.
  - "docker-node keepalive keeps pinging after failures": with `ping` stubbed to fail and
    `KEEPALIVE_INTERVAL=0.05` under `timeout 1`, the log has at least 3 pings.
- [ ] **Step 3:** Run `tests/run.sh`. Expected: the new assertions FAIL.
- [ ] **Step 4:** Implement `native/docker-node`, with the cgroup and `ip rule` commands from step 1.
- [ ] **Step 5:** Run `tests/run.sh` and shellcheck. Expected: `failures: 0`, and shellcheck clean.
- [ ] **Step 6:** Commit: `native: docker-node boot script (chroot mounts, dockerd, sshd, keepalive, network adb)`.

### Task 7: `bin/native-provision` and the shared Dokploy step

**Files:**
- Create: `bin/native-provision`, `native/daemon.json`
- Modify: `bin/lib.sh` (move phone-provision's step 7 into `dokploy_ensure_server`), `bin/phone-provision`
  (call it), `README.md` (Commands row)
- Test: `tests/test_lib.sh`, `tests/test_native_provision.sh`

**Interfaces:**
- Consumes: `native/docker-node` (Task 6), the Magisk root from Task 5.
- Produces:
  - `dokploy_ensure_server <name> <ip> <port> <description>`: prints the serverId. It creates the server
    when absent, updates the IP when it changed, and does nothing otherwise. The validate and setup wait
    stay in the callers.
  - `bin/native-provision <adb-target>`, idempotent:
    1. Alpine minirootfs (checksum-verified) into `/data/docker-node/root`.
    2. A sparse 64 GB ext4 `/data/docker-node/docker.ext4`, created only if absent.
    3. In the chroot, the aliyun mirror, then `apk add docker containerd runc iptables openssh-server bash curl`.
    4. The iptables legacy backend.
    5. `native/daemon.json`, with storage driver `overlay2`.
    6. sshd on 2222, key-only, with the Dokploy and operator keys.
    7. `native/docker-node` installed into service.d and run with `up`.
    8. `dokploy_ensure_server oneplus-8t-native 100.64.0.8 2222 …`, then setup and validate, as
       `phone-provision` step 7 does.

- [ ] **Step 1: Write the failing tests:**
  - In `tests/test_lib.sh`, with the curl stub pattern from `tests/test_phone_status.sh`:
    - "dokploy_ensure_server creates a missing server": the stub sees a POST to `server.create`.
    - "dokploy_ensure_server updates a changed IP": a POST to `server.update` with the new `ipAddress`.
    - "dokploy_ensure_server leaves a matching server alone": no POST.
  - In `tests/test_native_provision.sh`, with an adb stub:
    - "native-provision never re-creates an existing loop image": when `[ -f /data/docker-node/docker.ext4 ]`
      succeeds, no `mkfs.ext4` or `truncate` command is sent.
- [ ] **Step 2:** Run `tests/run.sh`. Expected: the new assertions FAIL.
- [ ] **Step 3:** Implement `dokploy_ensure_server` and switch `bin/phone-provision` step 7 to it. Its
  existing tests must still pass. Then implement `bin/native-provision` and `native/daemon.json`.
- [ ] **Step 4:** Run `tests/run.sh` and shellcheck. Expected: `failures: 0`, and shellcheck clean.
- [ ] **Step 5:** Run `bin/native-provision 100.64.0.8:5555`. Expected: it ends with
  `oneplus-8t-native 100.64.0.8 <serverId> validated`. A second run changes nothing and validates again.
- [ ] **Step 6:** Commit: `native-provision: Alpine chroot, Docker on a loop image, sshd, Dokploy server`.

### Task 8: `pins/phones` node kinds in `phone-status` and `phone-soak`

**Files:**
- Modify: `pins/phones` (a third column on every line: `podroid` or `native`), `bin/lib.sh`,
  `bin/phone-status`, `bin/phone-soak`, `bin/phone-provision` (it appends `podroid` when it adds a line)
- Test: `tests/test_lib.sh`, `tests/test_phone_status.sh`, `tests/test_phone_soak.sh`

**Interfaces:**
- Produces:
  - `phone_kind <serial> <phones-file>` prints `podroid|native`.
  - `android_node_name <pins-name>` strips a trailing `-podroid` or `-native`.
  - `phone-status` on a native line checks only the `tailscale` APK pin. Its `node:` field reports the
    Android node, and the Dokploy record is looked up by the pins name.
  - `phone-soak` on a native line sshes to the Android node's IP on 2222. It gets `box_ms` from
    `ping -c 1 100.64.0.7` inside the chroot, with `box_path` `icmp` or `timeout`, and writes `-` for
    watchdog, tailscaled pid and guest path.

- [ ] **Step 1: Write the failing tests:**
  - "phone_kind reads the third column": `ff254ff7 oneplus-8t-native native` gives `native`.
  - "android_node_name strips -podroid": `pixel-7-podroid` gives `pixel-7`.
  - "android_node_name strips -native": `oneplus-8t-native` gives `oneplus-8t`.
  - "phone-status passes a native phone without Podroid installed": the adb stub reports no
    `com.excp.podroid`, and the result is `rc=0`.
  - "phone-soak probes a native phone over the Android node's IP": the ssh stub logs `-p 2222 root@100.64.0.8`.
- [ ] **Step 2:** Run `tests/run.sh`. Expected: the new assertions FAIL.
- [ ] **Step 3:** Implement the changes and add the third column to all lines of `pins/phones`, with
  `podroid` for the three existing phones.
- [ ] **Step 4:** Run `tests/run.sh` and shellcheck. Expected: `failures: 0`, and shellcheck clean.
- [ ] **Step 5:** Commit: `pins/phones: node kinds; phone-status and phone-soak understand native nodes`.

### Task 9: Go live, unattended reboot, start the soak

**Files:**
- Modify: `pins/phones` (the 8T line becomes `ff254ff7 oneplus-8t-native native`), `docs/runbook.md`
  (go-live results and the update procedure)

- [ ] **Step 1:** Deploy Dokploy's nginx quickstart to `oneplus-8t-native` with published port 30000, then
  run `curl -s -o /dev/null -w '%{http_code}' http://100.64.0.8:30000/`. Expected: `200`.
- [ ] **Step 2:** Run `adb reboot` and don't touch the phone. Within 5 minutes, expected:
  - `ssh -p 2222 root@100.64.0.8 docker ps` lists `dokploy-traefik`
  - `server.validate` is ready
  - `adb connect 100.64.0.8:5555` works
  - the curl from step 1 returns `200`
- [ ] **Step 3:** Retire the Podroid VM without removing it. Touch the watchdog pause file, kill the
  watchdog, send `STOP_VM`, and turn off Podroid's "Start VM on boot" in its Settings. Then switch the
  `pins/phones` line.
- [ ] **Step 4:** Add the update procedure to the runbook, in order:
  1. Pick a LineageOS build and record its `build-manifest.xml` kernel commit.
  2. Check out that commit.
  3. Run `bin/kernel-build` against that build's boot.img.
  4. `fastboot boot`, then Magisk-patch, then flash.
  5. Sideload or re-enable the updater for the system update in the same sitting.
- [ ] **Step 5:** Restart the soak with the 8T included, using `bin/phone-soak run`. Comment the milestone
  on issue #3 and commit: `docs: oneplus-8t-native live; Podroid VM stopped; soak started`.

### Task 10: Soak gate and Podroid removal (7 days after Task 9)

- [ ] **Step 1:** Run `bin/phone-soak summary` over the 7 days and compare the 8T with the Pixels against
  the Global Constraints' gate. If it fails, stop and bring the failing rounds to Nick.
- [ ] **Step 2:** On a pass: uninstall Podroid from the 8T, then delete the Dokploy server
  `8mSnrG8CWIsLULZ_PjCyn` and the headscale node `oneplus-8t-podroid`.
- [ ] **Step 3:** Close issue #3 with the summary, update the runbook, and commit:
  `docs: 8T soak passed; Podroid removed from the 8T`.
