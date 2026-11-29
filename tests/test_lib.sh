# shellcheck shell=bash
# test_lib.sh — sourced by tests/run.sh; tests for bin/lib.sh pure functions.
# shellcheck disable=SC1091
source bin/lib.sh

assert_eq "1.104.5" "$(tailscale_latest_version tests/fixtures/tailscale-index.html)" "tailscale version parse"
assert_fails "tailscale no match exits 1" tailscale_latest_version /dev/null

assert_eq "v1.2.9 Podroid-v1.2.9-release.apk 3945c8c887f1df239501de6320fe5c8315bf9805029f530373d3244fee0d2a5f" \
  "$(podroid_latest tests/fixtures/podroid-release.json)" "podroid latest parse"
assert_fails "podroid no asset exits 1" podroid_latest /dev/null

tmp=$(mktemp -d)
printf 'hello\n' > "$tmp/good"
good_sum=$(sha256sum "$tmp/good" | cut -c1-64)
verify_sha256 "$tmp/good" "$good_sum"; assert_eq "0" "$?" "verify_sha256 passes on match"
assert_eq "yes" "$([ -f "$tmp/good" ] && echo yes)" "verify_sha256 keeps good file"
cp "$tmp/good" "$tmp/bad"; printf 'x' | dd of="$tmp/bad" bs=1 seek=1 conv=notrunc 2>/dev/null
assert_fails "verify_sha256 fails on mismatch" verify_sha256 "$tmp/bad" "$good_sum"
assert_eq "gone" "$([ -f "$tmp/bad" ] || echo gone)" "verify_sha256 deletes mismatched file"
rm -rf "$tmp"

# --- Task 3: phone-provision helpers ---
assert_eq "33" "$(parse_version_code "$(grep -m1 versionCode=33 tests/fixtures/pm-dump.txt)")" "parse_version_code"
assert_eq "" "$(parse_version_code "")" "parse_version_code empty when not installed"

assert_eq "pixel-7-podroid" "$(phone_node_name "Pixel 7" 28161FDH200LY1 tests/fixtures/phones)" "node name: known serial keeps its name"
assert_eq "pixel-7-podroid-ABCD" "$(phone_node_name "Pixel 7" ZZZZZZZZZZZABCD tests/fixtures/phones)" "node name: second Pixel 7 gets serial suffix"
assert_eq "pixel-6-pro-podroid" "$(phone_node_name "Pixel 6 Pro" 1234567890ABCDEF tests/fixtures/phones)" "node name: new model, no collision"

assert_eq "100.64.0.9" "$(node_ip_by_hostname tests/fixtures/ts-status.json pixel-7-podroid)" "node ip by hostname"
assert_fails "node ip unknown hostname exits 1" node_ip_by_hostname tests/fixtures/ts-status.json no-such-node

assert_eq "3RzoxeV75giJGcgX3ueCM" "$(find_server_id tests/fixtures/dokploy-servers.json pixel-7-podroid)" "find_server_id existing"
assert_eq "" "$(find_server_id tests/fixtures/dokploy-servers.json nope)" "find_server_id unknown is empty"

# --- Task 4: phone-status helpers ---
assert_eq "1.2.9" "$(parse_version_name "$(cat tests/fixtures/pm-dump.txt)")" "parse_version_name"
# a package that is not installed is an answer, not an error: callers assign under set -e -o pipefail
assert_eq "0" "$(parse_version_name 'Unable to find package: com.tailscale.ipn' >/dev/null; echo $?)" "parse_version_name succeeds with empty output when not installed"
assert_eq "0" "$(parse_version_code 'Unable to find package: com.tailscale.ipn' >/dev/null; echo $?)" "parse_version_code succeeds with empty output when not installed"
assert_eq "yes" "$(version_matches_pin 1.2.9 v1.2.9)" "version matches pin with v prefix"
assert_eq "no" "$(version_matches_pin 1.2.8 v1.2.9)" "version behind pin"
assert_eq "online" "$(node_state tests/fixtures/ts-status.json pixel-7-podroid)" "node_state online"
assert_eq "none" "$(node_state tests/fixtures/ts-status.json no-such)" "node_state none"
assert_eq "yes" "$(version_matches_pin 1.104.5-t788384763-gd8673104f 1.104.5)" "version matches pin ignoring build suffix"

# --- final review: duplicate / stale nodes ---
python3 -I - <<'PY'
import json
s=json.load(open("tests/fixtures/ts-status.json"))
dead={"HostName":"pixel-7-podroid","DNSName":"pixel-7-podroid-1.tn.nclar.ke.","TailscaleIPs":["100.64.0.42"],"Online":False}
s["Peer"]["dead"]=dead
json.dump(s,open("tests/fixtures/ts-status-dup.json","w"))
PY
assert_eq "100.64.0.9" "$(node_ip_by_hostname tests/fixtures/ts-status-dup.json pixel-7-podroid)" "node ip: DNS label wins over a stale duplicate HostName"
assert_eq "100.64.0.42" "$(node_ip_by_hostname tests/fixtures/ts-status-dup.json pixel-7-podroid-1)" "node ip: suffixed label is addressable"
assert_eq "none" "$(node_state tests/fixtures/ts-status-dup.json pixel-7-podroid-2)" "node_state: HostName alone does not match"

# --- stale headscale node before re-join ---
assert_eq "9" "$(stale_node_id tests/fixtures/hs-nodes.json pixel-7-podroid)" "stale_node_id: offline node of that name"
assert_eq "" "$(stale_node_id tests/fixtures/hs-nodes.json pixel-9-podroid)" "stale_node_id: no node is empty"
assert_fails "stale_node_id: online node of that name exits 1" stale_node_id tests/fixtures/hs-nodes.json pixel-6-pro-podroid

# --- phone-debloat ---
assert_eq "com.android.vending com.google.android.youtube" "$(packages_to_disable tests/fixtures/pm-enabled.txt pins/disable-packages | sort | tr '\n' ' ' | sed 's/ $//')" "packages_to_disable: listed AND currently enabled, comments ignored"

# --- charging limit ---
assert_eq "80%" "$(charge_limit_label 1)" "charge_limit_label: mode 1 is the 80% cap"
assert_eq "full" "$(charge_limit_label 0)" "charge_limit_label: mode 0 charges to full"
assert_eq "full" "$(charge_limit_label null)" "charge_limit_label: unset charges to full"

# docker_daemon_json_overlay2: merges "features.containerd-snapshotter=false" into existing daemon.json content
assert_eq '{"features": {"containerd-snapshotter": false}}' "$(docker_daemon_json_overlay2 '')" "daemon.json created when absent"
assert_eq '{"log-driver": "json-file", "features": {"containerd-snapshotter": false}}' "$(docker_daemon_json_overlay2 '{"log-driver":"json-file"}')" "daemon.json keeps existing top-level keys"
assert_eq '{"features": {"buildkit": true, "containerd-snapshotter": false}}' "$(docker_daemon_json_overlay2 '{"features":{"buildkit":true,"containerd-snapshotter":true}}')" "daemon.json keeps other features and overrides the snapshotter"

# dokploy_server_ready: validate output must show the main directory and a running traefik
assert_eq "0" "$(dokploy_server_ready '{"traefik":{"version":"3.6.25","enabled":true},"isMainDirectoryInstalled":true}'; echo $?)" "server ready with traefik up"
assert_eq "1" "$(dokploy_server_ready '{"traefik":{"version":"0.0.0","enabled":false},"isMainDirectoryInstalled":true}'; echo $?)" "server not ready without traefik"
assert_eq "1" "$(dokploy_server_ready '{"traefik":{"version":"3.6.25","enabled":true},"isMainDirectoryInstalled":false}'; echo $?)" "server not ready without main directory"
assert_eq "1" "$(dokploy_server_ready ''; echo $?)" "server not ready on empty validate output"

# --- native Docker: kernel-build helpers ---
cm_run() { # <fragment text> <.config text> → config_missing output
  local d; d=$(mktemp -d); printf '%s\n' "$1" > "$d/frag"; printf '%s\n' "$2" > "$d/config"
  config_missing "$d/frag" "$d/config"; rm -rf "$d"
}
assert_eq "" "$(cm_run 'CONFIG_VXLAN=y' 'CONFIG_VXLAN=y')" "config_missing is empty when the option is built in"
assert_eq "CONFIG_VXLAN" "$(cm_run 'CONFIG_VXLAN=y' '# CONFIG_VXLAN is not set')" "config_missing lists an option Kconfig turned off"
assert_eq "CONFIG_IP_VS" "$(cm_run 'CONFIG_IP_VS=y' 'CONFIG_TUN=y')" "config_missing lists an option missing from .config"
assert_eq "" "$(cm_run $'# note\n\nCONFIG_TUN=y' 'CONFIG_TUN=y')" "config_missing ignores comments and blank lines in the fragment"
KVER="Linux version 4.19.325-cip136-st20-perf-g078365e5318d (root@3530884dd66f) (Android clang version 22.0.2) #1 SMP PREEMPT"
assert_eq "yes" "$(kernel_matches_base "$KVER" 078365e5318de0a30a41f9707070b610bcd20f13)" "kernel_matches_base accepts the base image's commit"
assert_eq "no" "$(kernel_matches_base "$KVER" 9a15643e7397578ccbc356a20e9cc25c02e114f6)" "kernel_matches_base refuses a different commit"

# --- native nodes: pins/phones kinds ---
pf=$(mktemp); printf '28161FDH200LY1 pixel-7-podroid podroid\nff254ff7 oneplus-8t-native native\n' > "$pf"
assert_eq "native" "$(phone_kind ff254ff7 "$pf")" "phone_kind reads the third column"
assert_eq "podroid" "$(phone_kind 28161FDH200LY1 "$pf")" "phone_kind reads a podroid line"
rm -f "$pf"
assert_eq "pixel-7" "$(android_node_name pixel-7-podroid)" "android_node_name strips -podroid"
assert_eq "oneplus-8t" "$(android_node_name oneplus-8t-native)" "android_node_name strips -native"

# --- dokploy_ensure_server: create, update the IP, or leave alone (curl stubbed; it logs each API call) ---
des_run() { # <name> <ip> <current ip that server.one reports> → "<serverId printed>" then the logged POSTs
  local d out; d=$(mktemp -d)
  cat > "$d/curl" <<STUB
#!/bin/bash
m=GET; url=""; body=""
while [ \$# -gt 0 ]; do case "\$1" in -X) m=\$2; shift ;; -d) body=\$2; shift ;; http*) url=\$1 ;; esac; shift; done
path=\${url#*/api/}
[ "\$m" = POST ] && echo "POST \${path} \$body" >> "$d/posts"
case "\$path" in
  server.all) cat "$PWD/tests/fixtures/dokploy-servers.json" ;;
  server.one*) echo '{"ipAddress":"$3"}' ;;
  server.create) echo '{"serverId":"NEWSERVER"}' ;;
  *) echo '{}' ;;
esac
STUB
  chmod +x "$d/curl"
  out=$(DOKPLOY_TOKEN=x PATH="$d:$PATH" dokploy_ensure_server "$1" "$2" 2222 "test phone" 2>/dev/null)
  echo "$out"; cat "$d/posts" 2>/dev/null; rm -rf "$d"
}
out=$(des_run oneplus-8t-native 100.64.0.8 -)
assert_eq "NEWSERVER" "$(echo "$out" | head -1)" "dokploy_ensure_server prints the new serverId"
assert_eq "yes" "$(echo "$out" | grep '^POST server.create ' | grep -q '"ipAddress": "100.64.0.8"' && echo yes)" "dokploy_ensure_server creates a missing server"
out=$(des_run pixel-7-podroid 100.64.0.11 100.64.0.9)
assert_eq "3RzoxeV75giJGcgX3ueCM" "$(echo "$out" | head -1)" "dokploy_ensure_server prints an existing serverId"
assert_eq "yes" "$(echo "$out" | grep '^POST server.update ' | grep -q '"ipAddress": "100.64.0.11"' && echo yes)" "dokploy_ensure_server updates a changed IP"
assert_eq "" "$(des_run pixel-7-podroid 100.64.0.9 100.64.0.9 | grep '^POST')" "dokploy_ensure_server leaves a matching server alone"

# --- dokploy_setup_until_ready: run Dokploy's server setup only when validate says not ready, then wait ---
dsr_run() { # <validate bodies, one per call, space separated: r=ready n=notready> → "rc=<exit>" then the logged POSTs
  local d rc; d=$(mktemp -d); printf '%s\n' "$1" | tr ' ' '\n' > "$d/answers"
  cat > "$d/curl" <<STUB
#!/bin/bash
m=GET; url=""
while [ \$# -gt 0 ]; do case "\$1" in -X) m=\$2; shift ;; http*) url=\$1 ;; esac; shift; done
path=\${url#*/api/}; path=\${path%%\?*}
[ "\$m" = POST ] && { echo "POST \$path" >> "$d/posts"; echo '{}'; exit 0; }
a=\$(head -1 "$d/answers"); [ "\$(wc -l < "$d/answers")" -gt 1 ] && sed -i 1d "$d/answers"
[ "\$a" = r ] && echo '{"isMainDirectoryInstalled":true,"traefik":{"version":"3.7.16","enabled":true}}' || echo '{"isMainDirectoryInstalled":false}'
STUB
  chmod +x "$d/curl"
  (DOKPLOY_TOKEN=x DOKPLOY_SETUP_POLL=0 DOKPLOY_SETUP_TRIES=3 PATH="$d:$PATH" dokploy_setup_until_ready SID >/dev/null 2>&1); rc=$?
  echo "rc=$rc"; cat "$d/posts" 2>/dev/null; rm -rf "$d"
}
out=$(dsr_run "r")
assert_eq "rc=0" "$(echo "$out" | head -1)" "dokploy_setup_until_ready passes a server that is already ready"
assert_eq "" "$(echo "$out" | grep '^POST')" "dokploy_setup_until_ready does not re-run setup on a ready server"
out=$(dsr_run "n n r")
assert_eq "rc=0" "$(echo "$out" | head -1)" "dokploy_setup_until_ready waits until setup finishes"
assert_eq "POST server.setup" "$(echo "$out" | grep '^POST')" "dokploy_setup_until_ready runs setup once on a server that is not ready"
assert_eq "rc=1" "$(dsr_run "n" | head -1)" "dokploy_setup_until_ready fails when setup never completes"

# --- node_authorized_keys: Dokploy's deploy key and the operator's key, for every node's root ---
nak_run() { # <operator key file name or "none"> → node_authorized_keys output, then "rc=<exit>"
  local d out rc; d=$(mktemp -d); mkdir -p "$d/bin" "$d/home/.ssh"
  [ "$1" != none ] && echo "ssh-ed25519 OPERATORKEY nick@laptop" > "$d/home/.ssh/$1"
  printf '#!/bin/bash\necho %q\n' '[{"sshKeyId":"other","publicKey":"ssh-ed25519 WRONG x"},{"sshKeyId":"46etDVagTkjFQka2nEbhV","publicKey":"ssh-ed25519 DOKPLOYKEY dokploy\n"}]' > "$d/bin/curl"
  chmod +x "$d/bin/curl"
  out=$(HOME="$d/home" DOKPLOY_TOKEN=x PATH="$d/bin:$PATH" bash -c 'source bin/lib.sh; node_authorized_keys' 2>/dev/null); rc=$?
  printf '%s\nrc=%s\n' "$out" "$rc"; rm -rf "$d"
}
assert_eq $'ssh-ed25519 DOKPLOYKEY dokploy\nssh-ed25519 OPERATORKEY nick@laptop\nrc=0' "$(nak_run id_ed25519.pub)" "node_authorized_keys prints Dokploy's key, then the operator's"
assert_eq "ssh-ed25519 OPERATORKEY nick@laptop" "$(nak_run id_rsa.pub | sed -n 2p)" "node_authorized_keys falls back to the operator's id_rsa.pub"
assert_eq "rc=1" "$(nak_run none | tail -1)" "node_authorized_keys fails without an operator key"
# API failures must stop the caller (set -e), not hand back a stale or empty serverId
desf_run() { # <failing endpoint> <name> <ip> <current ip> → what a set -e caller prints, then "rc=<exit>"
  local d out rc; d=$(mktemp -d)
  cat > "$d/curl" <<STUB
#!/bin/bash
m=GET; url=""
while [ \$# -gt 0 ]; do case "\$1" in -X) m=\$2; shift ;; http*) url=\$1 ;; esac; shift; done
path=\${url#*/api/}
case "\$path" in $1*) exit 22 ;; esac
case "\$path" in
  server.all) cat "$PWD/tests/fixtures/dokploy-servers.json" ;;
  server.one*) echo '{"ipAddress":"$4"}' ;;
  server.create) echo '{"serverId":"NEWSERVER"}' ;;
  *) echo '{}' ;;
esac
STUB
  chmod +x "$d/curl"
  out=$(DOKPLOY_TOKEN=x PATH="$d:$PATH" bash -c 'set -euo pipefail; source bin/lib.sh; SID=$(dokploy_ensure_server "$1" "$2" 2222 test); echo "SID=[$SID]"' _ "$2" "$3" 2>/dev/null); rc=$?
  printf '%s\nrc=%s\n' "$out" "$rc"; rm -rf "$d"
}
assert_eq "rc=1" "$(desf_run server.create oneplus-8t-native 100.64.0.8 - | tail -1)" "dokploy_ensure_server stops its caller when server.create fails"
assert_eq "rc=1" "$(desf_run server.update pixel-7-podroid 100.64.0.11 100.64.0.9 | tail -1)" "dokploy_ensure_server stops its caller when server.update fails (no stale serverId)"
assert_eq "rc=1" "$(desf_run server.one pixel-7-podroid 100.64.0.11 100.64.0.9 | tail -1)" "dokploy_ensure_server stops its caller when server.one fails"
assert_eq "rc=1" "$(desf_run server.all oneplus-8t-native 100.64.0.8 - | tail -1)" "dokploy_ensure_server stops its caller when server.all fails"
