#!/bin/bash
# sindan_exporter.sh
#
# Prometheus exporter for SINDAN's non-aggressive Wi-Fi measurements, in the
# node_exporter "textfile collector" style: one run = one collection, written
# atomically to <TEXTFILE_DIR>/sindan_wifi.prom. Expose that directory with
# node_exporter (--collector.textfile.directory=<TEXTFILE_DIR>) or any static
# file server. Collection is separate from transport, so how the metrics get
# past NAT (PushProx, agent remote_write, ...) is decided outside this script.
#
# Neighbour list: first read the kernel's BSS cache ("iw dev <if> scan dump";
# entries expire ~30s after they were last seen), so a scan just done by
# sindan.sh or the OS is reused. Only if the cache is empty is a real scan
# triggered (timeout-guarded, see get_wlan_environment); while the interface
# is associated (the cache then always holds the current AP) a real scan is
# done every run, the cache being the fallback. Run this script
# periodically (e.g. every 600s): the run interval is the upper bound on how
# often it triggers a real scan.
#
# No explicit timestamps are written (Prometheus convention: samples take the
# scrape time). sindan_wifi_scan_timestamp_seconds carries the time of the last
# successful collection so stale data can be detected and alerted on, and
# sindan_wifi_neighbor_last_seen_timestamp_seconds (same labels as the RSSI
# series) the time of the collection that last saw each AP. Their change marks
# a new scan, for stores that poll more often than the scan interval.
#
# The identity of the observation point comes from the scrape target
# (instance label), so no host label is emitted here.
#
# Environment:
#   WLAN_IF=wlan0                    Wi-Fi interface
#   TEXTFILE_DIR=/tmp/sindan-metrics output directory
#   WLAN_SCAN_TIMEOUT=30             real-scan timeout in seconds
#   WLAN_LOCK_DIR=                   directory of the Wi-Fi locks shared with
#                                    sindan.sh (empty: no locking)
#   WLAN_LOCK_WAIT=300               seconds to wait for the lock
#
# version 0.1

set -u

cd "$(dirname "$0")" || exit 1
# shellcheck disable=SC1091
. ./sindan_func1.sh

WLAN_IF="${WLAN_IF:-wlan0}"
TEXTFILE_DIR="${TEXTFILE_DIR:-/tmp/sindan-metrics}"
OUT="$TEXTFILE_DIR/sindan_wifi.prom"

mkdir -p "$TEXTFILE_DIR" || exit 1

with_timeout() {
  if command -v timeout >/dev/null 2>&1; then
    timeout -k 5 "$@"
  else
    shift; "$@"
  fi
}

# --- Wi-Fi lock --------------------------------------------------------------
# With WLAN_LOCK_DIR the collection holds the interface's Wi-Fi lock (see
# with_wlan_lock in sindan_func1.sh), shared with sindan.sh, so a scan never
# runs during a speedtest bound to the same interface. When the lock stays
# busy for WLAN_LOCK_WAIT seconds this collection is skipped: the previous
# metrics stay, and sindan_wifi_scan_timestamp_seconds shows their age.
if [ -n "${WLAN_LOCK_DIR:-}" ] && [ -d "/sys/class/net/$WLAN_IF/wireless" ] &&
   command -v flock >/dev/null 2>&1; then
  mkdir -p "$WLAN_LOCK_DIR" || exit 1
  exec 9>"$WLAN_LOCK_DIR/$WLAN_IF.lock"
  if ! flock -w "${WLAN_LOCK_WAIT:-300}" 9; then
    echo "sindan_exporter: Wi-Fi lock of $WLAN_IF busy for ${WLAN_LOCK_WAIT:-300}s; collection skipped" 1>&2
    exit 0
  fi
fi

# --- collect -----------------------------------------------------------------
# Rows are tab-separated so SSIDs containing commas stay intact (iw escapes
# non-printable characters such as tab in SSIDs).
TAB=$'\t'
triggered=0
# While the interface is associated the cache always holds the current AP, so
# it never looks empty: scan for real then, and fall back to the cache only if
# that scan fails (e.g. the supplicant is busy).
if with_timeout 10 iw dev "$WLAN_IF" link 2>/dev/null | grep -q '^Connected'; then
  rows=""
else
  rows=$(with_timeout 10 iw dev "$WLAN_IF" scan dump 2>/dev/null | parse_wlan_scan "$TAB")
fi
if [ -z "$rows" ]; then
  triggered=1
  rows=$(with_timeout "${WLAN_SCAN_TIMEOUT:-30}" iw dev "$WLAN_IF" scan 2>/dev/null \
         | parse_wlan_scan "$TAB")
  if [ -z "$rows" ]; then
    triggered=0
    rows=$(with_timeout 10 iw dev "$WLAN_IF" scan dump 2>/dev/null | parse_wlan_scan "$TAB")
  fi
fi

# --- render ------------------------------------------------------------------
now=$(date -u '+%s')
# Keep the previous success time when this collection failed.
last_ok=$(awk '/^sindan_wifi_scan_timestamp_seconds/ {print $NF}' "$OUT" 2>/dev/null)

tmp=$(mktemp "$TEXTFILE_DIR/.sindan_wifi.prom.XXXXXX") || exit 1
trap 'rm -f "$tmp"' EXIT

printf '%s\n' "$rows" | awk -F'\t' -v ifname="$WLAN_IF" -v triggered="$triggered" \
                            -v now="$now" -v last_ok="${last_ok:-}" '
# Label escaping. Backslashes are doubled with "&&" (the match, twice): a
# "\\\\" replacement yields a single backslash in mawk, which left the \xNN
# that iw prints (e.g. hidden SSIDs) as an invalid escape and node_exporter
# dropped the file. (No apostrophes here: this program is single-quoted.)
function esc(v) { gsub(/\\/, "&&", v); gsub(/"/, "\\\"", v); return v }
BEGIN {
  print "# HELP sindan_wifi_neighbor_rssi_dbm RSSI of a neighbour AP in the latest Wi-Fi scan."
  print "# TYPE sindan_wifi_neighbor_rssi_dbm gauge"
  n = 0
}
# BSSID SSID Mode Band Channel Bandwidth Security RSSI
$1 != "" && $8 ~ /^-?[0-9]+(\.[0-9]+)?$/ {
  lbl[n] = sprintf("ifname=\"%s\",bssid=\"%s\",ssid=\"%s\",mode=\"%s\",band=\"%s\",channel=\"%s\",bandwidth=\"%s\",security=\"%s\"", \
                   esc(ifname), esc($1), esc($2), esc($3), esc($4), esc($5), esc($6), esc($7))
  printf "sindan_wifi_neighbor_rssi_dbm{%s} %s\n", lbl[n], $8
  n++
}
END {
  ok = (n > 0) ? 1 : 0
  ts = ok ? now : last_ok
  # Same labels as the RSSI series, so a store that merges same-label series
  # into one document (perfSONAR logstash) can pick one sample per scan.
  if (n > 0) {
    print "# HELP sindan_wifi_neighbor_last_seen_timestamp_seconds Unix time of the latest collection that saw this neighbour AP."
    print "# TYPE sindan_wifi_neighbor_last_seen_timestamp_seconds gauge"
    for (i = 0; i < n; i++)
      printf "sindan_wifi_neighbor_last_seen_timestamp_seconds{%s} %s\n", lbl[i], now
  }
  print "# HELP sindan_wifi_neighbors Number of neighbour APs in the latest Wi-Fi scan."
  print "# TYPE sindan_wifi_neighbors gauge"
  printf "sindan_wifi_neighbors{ifname=\"%s\"} %d\n", esc(ifname), n
  print "# HELP sindan_wifi_scan_success 1 if the latest collection returned neighbour APs."
  print "# TYPE sindan_wifi_scan_success gauge"
  printf "sindan_wifi_scan_success{ifname=\"%s\"} %d\n", esc(ifname), ok
  print "# HELP sindan_wifi_scan_triggered 1 if the latest collection did a real scan (BSS cache empty, or the interface associated)."
  print "# TYPE sindan_wifi_scan_triggered gauge"
  printf "sindan_wifi_scan_triggered{ifname=\"%s\"} %d\n", esc(ifname), triggered
  if (ts != "") {
    print "# HELP sindan_wifi_scan_timestamp_seconds Unix time of the last successful collection."
    print "# TYPE sindan_wifi_scan_timestamp_seconds gauge"
    printf "sindan_wifi_scan_timestamp_seconds{ifname=\"%s\"} %s\n", esc(ifname), ts
  }
}' > "$tmp" || exit 1

chmod 644 "$tmp"
mv -f "$tmp" "$OUT"
exit 0
