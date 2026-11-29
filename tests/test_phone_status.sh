# shellcheck shell=bash
# phone-status with adb, tailscale and curl stubbed: one attached Pixel 7 (pins/phones names it
# pixel-7-podroid), tailnet state from tests/fixtures/ts-status.json, servers from dokploy-servers.json.
ps_run() { # <tailscale status json> -> phone-status stdout, then "rc=<exit code>"
  local d out rc; d=$(mktemp -d); mkdir "$d/bin"
  cat > "$d/bin/adb" <<STUB
#!/bin/bash
case "\$*" in
  devices) printf 'List of devices attached\n28161FDH200LY1\tdevice\n' ;;
  *"getprop ro.serialno"*) echo 28161FDH200LY1 ;;
  *"getprop ro.product.model"*) echo "Pixel 7" ;;
  *"dumpsys package com.tailscale.ipn"*) echo "    versionName=$(sed 's/^v//' pins/tailscale.version)" ;;
  *"dumpsys package com.excp.podroid"*) echo "    versionName=$(sed 's/^v//' pins/podroid.version)" ;;
  *charge_optimization_mode*) echo 1 ;;
  *) exit 1 ;;
esac
STUB
  printf '#!/bin/bash\ncat %q\n' "$1" > "$d/bin/tailscale"
  printf '#!/bin/bash\ncat %q\n' "$PWD/tests/fixtures/dokploy-servers.json" > "$d/bin/curl"
  chmod +x "$d/bin/"*
  out=$(DOKPLOY_TOKEN=x LOG_FILE="$d/log" PATH="$d/bin:$PATH" timeout 20 bin/phone-status 2>&1); rc=$?
  printf '%s\nrc=%s\n' "$out" "$rc"; rm -rf "$d"
}
r=$(ps_run tests/fixtures/ts-status.json)
assert_eq "yes" "$(echo "$r" | grep -q 'node:online android-node:online' && echo yes)" "phone-status shows the guest node and the phone's Android node"
assert_eq "rc=0" "$(echo "$r" | tail -1)" "phone-status passes when both nodes are online"
off=$(mktemp); python3 -I - tests/fixtures/ts-status.json "$off" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
for p in s["Peer"].values():
    if p["DNSName"].startswith("pixel-7."): p["Online"] = False
json.dump(s, open(sys.argv[2], "w"))
PY
r=$(ps_run "$off"); rm -f "$off"
assert_eq "yes" "$(echo "$r" | grep -q 'android-node:offline' && echo yes)" "phone-status reports an offline Android node"
assert_eq "rc=1" "$(echo "$r" | tail -1)" "phone-status fails when the Android node is offline (no adb over the tailnet)"

# a native phone (Docker in a chroot, no Podroid): its line in PHONES_FILE says native, its tailnet node is
# the Android node, and Podroid not being installed is not a failure
psn_run() { # -> phone-status stdout, then "rc=<exit code>"
  local d out rc; d=$(mktemp -d); mkdir "$d/bin"
  printf 'ff254ff7 oneplus-8t-native native\n' > "$d/phones"
  python3 -I - tests/fixtures/ts-status.json tests/fixtures/dokploy-servers.json "$d" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["Peer"]["native"] = {"HostName": "oneplus-8t", "DNSName": "oneplus-8t.tn.nclar.ke.", "TailscaleIPs": ["100.64.0.8"], "Online": True}
json.dump(s, open(sys.argv[3] + "/ts.json", "w"))
d = json.load(open(sys.argv[2])); d.append({"name": "oneplus-8t-native", "serverId": "NATIVEID", "serverStatus": "active"})
json.dump(d, open(sys.argv[3] + "/servers.json", "w"))
PY
  cat > "$d/bin/adb" <<STUB
#!/bin/bash
case "\$*" in
  devices) printf 'List of devices attached\n100.64.0.8:5555\tdevice\n' ;;
  *"getprop ro.serialno"*) echo ff254ff7 ;;
  *"getprop ro.product.model"*) echo KB2000 ;;
  *"dumpsys package com.tailscale.ipn"*) echo "    versionName=$(sed 's/^v//' pins/tailscale.version)" ;;
  *"dumpsys package com.excp.podroid"*) echo "Unable to find package: com.excp.podroid" ;;
  *charge_optimization_mode*) echo 1 ;;
  *) exit 1 ;;
esac
STUB
  printf '#!/bin/bash\ncat %q\n' "$d/ts.json" > "$d/bin/tailscale"
  printf '#!/bin/bash\ncat %q\n' "$d/servers.json" > "$d/bin/curl"
  chmod +x "$d/bin/"*
  out=$(PHONES_FILE="$d/phones" DOKPLOY_TOKEN=x LOG_FILE="$d/log" PATH="$d/bin:$PATH" timeout 20 bin/phone-status 2>&1); rc=$?
  printf '%s\nrc=%s\n' "$out" "$rc"; rm -rf "$d"
}
r=$(psn_run)
assert_eq "rc=0" "$(echo "$r" | tail -1)" "phone-status passes a native phone without Podroid installed"
assert_eq "yes" "$(echo "$r" | grep -q 'node:online android-node:online dokploy:active' && echo yes)" "phone-status reports a native phone's Android node and its Dokploy server"
