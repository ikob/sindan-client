#!/bin/bash
# Tests for ST_RAW_DIR: raw speedtest documents (write_speedtest_raw).

. "$(dirname "$0")/lib.sh"

# inonius_v3cli --json of the ant fork, IPv4 and IPv6, windows on IPv6 only.
RAW_JSON='{"timestamp":1796423000,"ipv4_available":true,"ipv6_available":true,
 "ipv4_info":{"ip":"192.0.2.5","port":1,"is_ipv4":true,"org":"AS64512 Example","mss":1460},
 "ipv6_info":{"ip":"2001:db8::5","port":1,"is_ipv4":false,"org":"AS64512 Example","mss":1440},
 "result":[
  {"speedtest_type":"IPv4","timestamp":1796423100,"server":"ipv4-librespeed1",
   "upload":900.5,"download":935.1,"ping":3,"jitter":0.1},
  {"speedtest_type":"IPv6","timestamp":1796423050,"server":"ipv6-librespeed2",
   "upload":1800,"download":7500,"ping":2,"jitter":0,
   "windows":{"window_bytes":10485760,"streams":3,"duration_s":15,
    "download_chunk_mib":100,"upload_size_kib":1024,
    "download":{"start_us":1796423020000000,"duration_us":15600000,
                "total_bytes":31457280,"t_us":[100000,200000,300000]}}}]}'

setup_raw() {
  require_json_tool
  load_funcs funcb func6
  ST_RAW_DIR="$T/raw"
}

link_snapshot() { printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s' "$@"; }

test_one_file_per_ip_version_named_by_test_time() {
  setup_raw
  write_speedtest_raw https://api.example/ eth1 "$RAW_JSON" "$(link_snapshot "" "" "" "" "" "" 100000)"
  assert_eq "1796423050-eth1-ipv6.json 1796423100-eth1-ipv4.json" \
    "$(cd "$ST_RAW_DIR" && echo *.json)" "files"
}

test_document_has_result_labels_link_and_windows() {
  setup_raw
  write_speedtest_raw https://api.example/ eth1 "$RAW_JSON" "$(link_snapshot "" "" "" "" "" "" 100000)"
  local f="$ST_RAW_DIR/1796423050-eth1-ipv6.json"
  assert_json_valid "$f"
  assert_eq "sindan_speedtest_raw 2026-12-04T22:24:10Z" \
    "$(jq -r '"\(.type) \(."@timestamp")"' "$f")" "type, @timestamp"
  assert_eq "eth1 6 ipv6-librespeed2 https://api.example/ AS64512 Example" \
    "$(jq -r '.meta.labels | "\(.interface) \(.ip_version) \(.server) \(.endpoint) \(.org)"' "$f")" "labels"
  assert_eq "true 7500 1800 2 1440" \
    "$(jq -r '.result | "\(.success) \(.download_mbps) \(.upload_mbps) \(.ping_ms) \(.mss)"' "$f")" "result"
  assert_eq '{"speed_mbps":100000}' "$(jq -c .link "$f")" "only known link values"
  assert_eq "10485760 3 300000" \
    "$(jq -r '.windows | "\(.window_bytes) \(.download.t_us | length) \(.download.t_us[-1])"' "$f")" "windows"
}

test_link_after_the_test() {
  setup_raw
  write_speedtest_raw https://api.example/ wlan0 "$RAW_JSON" \
    "$(link_snapshot net 02:00:00:00:00:01 5300 -60 24.0 54.0 "")" \
    "$(link_snapshot net 02:00:00:00:00:02 5300 -58 433.3 390.0 "")"
  local f="$ST_RAW_DIR/1796423100-wlan0-ipv4.json"
  assert_eq "true net 02:00:00:00:00:01" "$(jq -r '"\(.link.tx_bitrate_mbps == 24) \(.meta.labels.ssid) \(.meta.labels.bssid)"' "$f")" "before: link and labels"
  assert_eq 'net 02:00:00:00:00:02 true true true true' \
    "$(jq -r '.link_after | "\(.ssid) \(.bssid) \(.tx_bitrate_mbps == 433.3) \(.rx_bitrate_mbps == 390) \(.signal_dbm == -58) \(.frequency_mhz == 5300)"' "$f")" "after"
  write_speedtest_raw_failure https://api.example/ wlan0 3 "" "$(link_snapshot "" "" "" "" "" "" 1000)"
  assert_eq '{"speed_mbps":1000}' "$(jq -c .link_after "$ST_RAW_DIR"/*-wlan0-failed.json)" "failure: after"
}

test_no_link_after_without_it() {
  setup_raw
  write_speedtest_raw https://api.example/ eth1 "$RAW_JSON" "$(link_snapshot "" "" "" "" "" "" 1000)"
  assert_eq "false" "$(jq 'has("link_after")' "$ST_RAW_DIR/1796423100-eth1-ipv4.json")" "no link_after"
}

test_no_windows_from_a_client_without_them() {
  setup_raw
  write_speedtest_raw https://api.example/ eth1 "$RAW_JSON"
  assert_eq "false" "$(jq 'has("windows")' "$ST_RAW_DIR/1796423100-eth1-ipv4.json")" "ipv4"
}

test_nothing_for_a_result_without_entries() {
  setup_raw
  write_speedtest_raw https://api.example/ eth1 '{"timestamp":1,"result":[]}'
  assert_eq "" "$(ls "$ST_RAW_DIR")" "no files"
}

test_old_files_are_removed() {
  setup_raw
  mkdir -p "$ST_RAW_DIR"
  touch -t 202001010000 "$ST_RAW_DIR/1577836800-eth1-ipv4.json"
  ST_RAW_KEEP_DAYS=7
  write_speedtest_raw https://api.example/ eth1 "$RAW_JSON"
  [ -e "$ST_RAW_DIR/1577836800-eth1-ipv4.json" ] && fail "old file kept"
  assert_eq 2 "$(ls "$ST_RAW_DIR" | wc -l | tr -d ' ')" "new files"
}

test_a_failed_test_leaves_one_document() {
  setup_raw
  write_speedtest_raw_failure https://api.example/ eth1 3 "$(link_snapshot "" "" "" "" "" "" 1000)"
  local f
  f=$(cd "$ST_RAW_DIR" && echo *-eth1-failed.json)
  [ -e "$ST_RAW_DIR/$f" ] || fail "no failed document: $(ls "$ST_RAW_DIR")"
  assert_json_valid "$ST_RAW_DIR/$f"
  assert_eq "sindan_speedtest_raw false 3 eth1 false 1000" \
    "$(jq -r '"\(.type) \(.result.success) \(.result.exit_status) \(.meta.labels.interface) \(.meta.labels | has("ip_version")) \(.link.speed_mbps)"' "$ST_RAW_DIR/$f")" "document"
  assert_eq "${f%%-*}" "$(jq -r .result.timestamp "$ST_RAW_DIR/$f")" "named by the attempt time"
}

fake_v3cli() {  # $1: help text
  mkdir -p "$T/st/bin"
  cat > "$T/st/bin/inonius_v3cli" <<EOS
#!/bin/sh
case " \$* " in *" --help "*) echo "$1"; exit 0 ;; esac
echo "\$*"
EOS
  chmod +x "$T/st/bin/inonius_v3cli"
}

test_window_bytes_default_1MiB_with_the_fork() {
  load_funcs funcb func6
  fake_v3cli "  --window-bytes int   window"
  unset ST_WINDOW_BYTES
  assert_eq "-e https://x/ -i eth1 --window-bytes 1048576 --json" "$(cd "$T/st" && do_speedtest https://x/ eth1)" "default"
  ST_WINDOW_BYTES=10485760
  assert_eq "-e https://x/ --window-bytes 10485760 --json" "$(cd "$T/st" && do_speedtest https://x/)" "set"
  ST_WINDOW_BYTES=""
  assert_eq "-e https://x/ --json" "$(cd "$T/st" && do_speedtest https://x/)" "empty: client default"
}

test_window_bytes_per_interface() {
  load_funcs funcb func6
  fake_v3cli "  --window-bytes int   window"
  ST_WINDOW_BYTES="1048576 hg0=10485760"
  assert_eq "-e https://x/ -i hg0 --window-bytes 10485760 --json" "$(cd "$T/st" && do_speedtest https://x/ hg0)" "override"
  assert_eq "-e https://x/ -i eth1 --window-bytes 1048576 --json" "$(cd "$T/st" && do_speedtest https://x/ eth1)" "default"
  DEVNAME=hg0
  assert_eq "-e https://x/ --window-bytes 10485760 --json" "$(cd "$T/st" && do_speedtest https://x/)" "unbound: DEVNAME"
  ST_WINDOW_BYTES="hg0=10485760"; DEVNAME=eth1
  assert_eq "-e https://x/ --json" "$(cd "$T/st" && do_speedtest https://x/)" "no default"
}

test_no_window_bytes_for_a_client_without_it() {
  load_funcs funcb func6
  fake_v3cli "  -e string  endpoint"
  ST_WINDOW_BYTES=1048576
  assert_eq "-e https://x/ -i eth1 --json" "$(cd "$T/st" && set -u && do_speedtest https://x/ eth1)" "upstream"
}

test_extra_args_per_endpoint() {
  load_funcs funcb func6
  fake_v3cli "  --window-bytes int   window"
  ST_WINDOW_BYTES=""
  ST_SRV_ARGS="https://st:8443/|-k --ipv4-endpoint https://st:8443/v4; https://y/|-q"
  assert_eq "-e https://st:8443/ -i eth1 -k --ipv4-endpoint https://st:8443/v4 --json" \
    "$(cd "$T/st" && set -u && do_speedtest https://st:8443/ eth1)" "internal"
  assert_eq "-e https://y/ -q --json" "$(cd "$T/st" && do_speedtest https://y/)" "second entry"
  assert_eq "-e https://x/ --json" "$(cd "$T/st" && set -u && do_speedtest https://x/)" "no entry"
  unset ST_SRV_ARGS
  assert_eq "-e https://x/ --json" "$(cd "$T/st" && set -u && do_speedtest https://x/)" "unset"
}

test_target_label_from_the_endpoint_name() {
  setup_raw
  ST_SRV_TARGETS="https://api.example/=inonius https://st:8443/=internal"
  write_speedtest_raw https://st:8443/ eth1 "$RAW_JSON"
  assert_eq "internal internal" \
    "$(jq -r .meta.labels.target "$ST_RAW_DIR"/1796423100-eth1-ipv4.json "$ST_RAW_DIR"/1796423050-eth1-ipv6.json | tr '\n' ' ' | sed 's/ $//')" "both documents"
  write_speedtest_raw_failure https://st:8443/ eth1 3
  assert_eq "internal" "$(jq -r .meta.labels.target "$ST_RAW_DIR"/*-eth1-failed.json)" "failure"
  rm -f "$ST_RAW_DIR"/*.json
  write_speedtest_raw https://other/ eth1 "$RAW_JSON"
  assert_eq "false" "$(jq '.meta.labels | has("target")' "$ST_RAW_DIR"/1796423100-eth1-ipv4.json)" "unnamed: no label"
}

test_endpoint_limited_to_some_interfaces() {
  load_funcs funcb func6
  ST_SRV_DEVNAMES="https://st:8443/=eth1,eth2"
  speedtest_dev_allowed https://st:8443/ eth1 && r=yes || r=no
  assert_eq yes "$r" "listed"
  speedtest_dev_allowed https://st:8443/ hg0 && r=yes || r=no
  assert_eq no "$r" "not listed"
  speedtest_dev_allowed https://api.example/ hg0 && r=yes || r=no
  assert_eq yes "$r" "endpoint without a pair"
  unset ST_SRV_DEVNAMES
  speedtest_dev_allowed https://st:8443/ hg0 && r=yes || r=no
  assert_eq yes "$r" "unset"
}

run_tests
