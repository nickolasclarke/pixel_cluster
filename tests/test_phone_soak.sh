# shellcheck shell=bash disable=SC2016  # stub bodies are single-quoted on purpose: they expand inside the stub
# phone-soak: parsers for its probe outputs, and the summary of a soak file (tests/fixtures/soak.tsv).
# shellcheck disable=SC1091
source bin/lib.sh
assert_eq "163 derp" "$(ts_ping_result 'pong from pixel-7-podroid (100.64.0.11) via DERP(cn) in 163ms
direct connection not established')" "ts_ping_result: relayed pong"
assert_eq "261 direct" "$(ts_ping_result 'pong from pixel-7 (100.64.0.12) via 192.168.15.141:45410 in 261ms')" "ts_ping_result: direct pong"
assert_eq "- timeout" "$(ts_ping_result 'ping "100.64.0.11" timed out')" "ts_ping_result: no pong"
assert_eq "1234 direct" "$(ts_ping_result 'pong from dokploy (100.64.0.7) via 165.22.145.26:41641 in 1.234s')" "ts_ping_result: latency over a second is printed in seconds"
assert_eq "2000 derp" "$(ts_ping_result 'pong from dokploy (100.64.0.7) via DERP(sfo) in 2s')" "ts_ping_result: whole seconds"
assert_eq "1 direct" "$(ts_ping_result 'pong from pixel-7 (100.64.0.12) via 192.168.15.141:41641 in 850µs')" "ts_ping_result: sub-millisecond rounds to the nearest ms"
assert_eq "805" "$(ping_avg_ms '3 packets transmitted, 3 received, 0% packet loss, time 2003ms
rtt min/avg/max/mdev = 10.123/805.456/1600.789/700.001 ms')" "ping_avg_ms: rounds the average"
assert_eq "-" "$(ping_avg_ms '3 packets transmitted, 0 received, 100% packet loss, time 2003ms')" "ping_avg_ms: all lost"

s=$(bin/phone-soak summary tests/fixtures/soak.tsv)
p7=$(echo "$s" | sed -n '/^pixel-7-podroid/,/^pixel-6/p')
assert_eq "yes" "$(echo "$p7" | grep -q 'rounds 5 (laptop offline 1)' && echo yes)" "soak summary: counts rounds and laptop-offline rounds"
assert_eq "yes" "$(echo "$p7" | grep -q 'max gap 15m' && echo yes)" "soak summary: largest gap between rounds"
assert_eq "yes" "$(echo "$p7" | grep -q 'guest ssh 3/4' && echo yes)" "soak summary: guest ssh ok over laptop-online rounds"
assert_eq "yes" "$(echo "$p7" | grep -q 'android pong 3/4' && echo yes)" "soak summary: android tailnet pongs"
assert_eq "yes" "$(echo "$p7" | grep -q 'dokploy ready 3/4' && echo yes)" "soak summary: dokploy ready"
assert_eq "yes" "$(echo "$p7" | grep -q 'guest->box direct 2/4, relayed 1, timeout 1' && echo yes)" "soak summary: guest to Dokploy box path"
assert_eq "yes" "$(echo "$p7" | grep -q 'lan ms screen off: median 805 max 1600 (n 3); screen on: median 36 max 36 (n 1)' && echo yes)" "soak summary: LAN latency split by screen state"
assert_eq "yes" "$(echo "$p7" | grep -q 'restarts: vm 1, tailscaled 1, watchdog-triggered 1; watchdog dead 1' && echo yes)" "soak summary: VM, tailscaled and watchdog restarts"
assert_eq "yes" "$(echo "$p7" | grep -q '23:05:00 ssh dokploy box' && echo yes)" "soak summary: lists failing rounds with what failed"
p6=$(echo "$s" | sed -n '/^pixel-6-pro-podroid/,$p')
assert_eq "yes" "$(echo "$p6" | grep -q 'restarts: vm 0, tailscaled 0, watchdog-triggered 0; watchdog dead 0' && echo yes)" "soak summary: phones are summarised separately"

# dokploy_validate_state: ready / notready from the body, error-<http code> when the call fails
# (000 = the laptop never got an answer from the Dokploy API; 5xx = Dokploy could not reach the guest)
dv_run() { # <http code> <body> -> dokploy_validate_state output, with curl stubbed
  local d; d=$(mktemp -d)
  printf '#!/bin/bash\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && { printf %%s %q > "$2"; shift; }; shift; done\nprintf %%s %q\n' "$2" "$1" > "$d/curl"
  chmod +x "$d/curl"; DOKPLOY_TOKEN=x PATH="$d:$PATH" dokploy_validate_state SID; rm -rf "$d"
}
assert_eq "ready" "$(dv_run 200 '{"isMainDirectoryInstalled":true,"traefik":{"version":"3.7.16","enabled":true}}')" "dokploy_validate_state: ready"
assert_eq "notready" "$(dv_run 200 '{"isMainDirectoryInstalled":false}')" "dokploy_validate_state: answered but not ready"
assert_eq "error-500" "$(dv_run 500 '{"message":"ssh timeout"}')" "dokploy_validate_state: API error carries the HTTP code"
assert_eq "error-000" "$(dv_run 000 '')" "dokploy_validate_state: no answer from the API"

# native nodes: the box probe is a plain ICMP ping from the chroot (no tailscale CLI there)
assert_eq "214 icmp" "$(icmp_ping_result '64 bytes from 100.64.0.7: seq=0 ttl=64 time=214.330 ms')" "icmp_ping_result: a reply"
assert_eq "- timeout" "$(icmp_ping_result '1 packets transmitted, 0 packets received, 100% packet loss')" "icmp_ping_result: no reply"
# phone-soak run against one phone, every external command stubbed; the ssh stub logs its target
soak_run() { # <pins line> <ssh stub output> -> "<ssh log>" then "--row" and the soak row for that phone
  local d; d=$(mktemp -d); mkdir "$d/bin"
  printf '%s\n' "$1" > "$d/phones"; printf '%s\n' "$2" > "$d/ssh.out"
  python3 -I - tests/fixtures/ts-status.json "$d/ts.json" <<'PYX'
import json, sys
s = json.load(open(sys.argv[1]))
s["Peer"]["native"] = {"HostName": "oneplus-8t", "DNSName": "oneplus-8t.tn.nclar.ke.", "TailscaleIPs": ["100.64.0.8"], "Online": True}
json.dump(s, open(sys.argv[2], "w"))
PYX
  cat > "$d/bin/tailscale" <<STUB
#!/bin/bash
case "\$1" in status) cat "$d/ts.json" ;; ping) echo "pong from x (\$5) via 192.168.15.165:41641 in 70ms" ;; esac
STUB
  printf '#!/bin/bash\necho "ssh $*" >> %q\ncat %q\n' "$d/ssh.log" "$d/ssh.out" > "$d/bin/ssh"
  printf '#!/bin/bash\ncase "$*" in devices) printf "List of devices attached\\n100.64.0.8:5555\\tdevice\\n" ;; *shell*) printf "lan=192.168.15.165\\nscreen=Asleep\\nmem=3000\\nwd_restarts=2\\nwd=alive\\n" ;; esac\n' > "$d/bin/adb"
  printf '#!/bin/bash\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && { echo "{}" > "$2"; shift; }; shift; done\necho 200\n' > "$d/bin/curl"
  printf '#!/bin/bash\necho "rtt min/avg/max/mdev = 5.0/6.0/7.0/1.0 ms"\n' > "$d/bin/ping"
  printf '#!/bin/bash\necho "default via 192.168.15.1 dev wlan0"\n' > "$d/bin/ip"
  chmod +x "$d/bin/"*
  PHONES_FILE="$d/phones" SOAK_INTERVAL=30 DOKPLOY_TOKEN=x LOG_FILE="$d/log" PATH="$d/bin:$PATH" timeout 8 bin/phone-soak run "$d/soak.tsv" >/dev/null 2>&1
  cat "$d/ssh.log" 2>/dev/null; echo "--row"; sed -n 2p "$d/soak.tsv"; rm -rf "$d"
}
out=$(soak_run 'ff254ff7 oneplus-8t-native native' $'ssh=ok\nuptime=100\ntsd=-\nmem=900\nload=0.5\n64 bytes from 100.64.0.7: seq=0 ttl=64 time=214.330 ms')
assert_eq "yes" "$(echo "$out" | grep '^ssh ' | grep -q -- '-p 2222 root@100.64.0.8' && echo yes)" "phone-soak probes a native phone over the Android node's IP"
assert_eq "214	icmp" "$(echo "$out" | sed -n '/^--row/,$p' | tail -1 | cut -f15-16)" "phone-soak records the native box probe as icmp"
assert_eq "-	-" "$(echo "$out" | sed -n '/^--row/,$p' | tail -1 | cut -f18-19)" "phone-soak writes no watchdog fields for a native phone"
out=$(soak_run '28161FDH200LY1 pixel-7-podroid podroid' $'ssh=ok\nuptime=100\ntsd=995\nmem=900\nload=0.5\npong from dokploy (100.64.0.7) via 165.22.145.26:41641 in 226ms')
assert_eq "yes" "$(echo "$out" | grep '^ssh ' | grep -q -- '-p 2222 root@100.64.0.9' && echo yes)" "phone-soak probes a podroid phone over its guest's IP"
assert_eq "995	900	0.5	226	direct" "$(echo "$out" | sed -n '/^--row/,$p' | tail -1 | cut -f12-16)" "phone-soak records a podroid guest's tailscaled pid and its tailscale ping to the box"
assert_eq "alive	2" "$(echo "$out" | sed -n '/^--row/,$p' | tail -1 | cut -f18-19)" "phone-soak records the podroid watchdog"
