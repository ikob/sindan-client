#!/bin/bash
# sindan_speedtest_exporter.sh
#
# Prometheus exporter for SINDAN's iNonius speed test, in the node_exporter
# "textfile collector" style (same as sindan_exporter.sh): one run = one
# measurement per endpoint, written atomically to
# <TEXTFILE_DIR>/sindan_speedtest.prom. Transport (pull by perfSONAR's
# hostmetrics, or a push agent) is decided outside this script.
#
# A speed test loads the link, so run this script on its own schedule, apart
# from the non-aggressive Wi-Fi exporter (e.g. every 3600s; 60s while testing).
#
# Values are exported as inonius_v3cli reports them (Mbps, ms): raw data, no
# conversion. Samples take the scrape time, so the time of each measurement is
# carried by sindan_speedtest_timestamp_seconds (the timestamp inonius_v3cli
# reports for that result). A store that polls more often than the test
# interval sees repeated samples; a change of that timestamp marks a new
# measurement.
#
# If a run fails, the previous measurement series are kept unchanged (their
# timestamps show their age) and only sindan_speedtest_success drops to 0.
#
# Environment:
#   ST_SRVS=https://api.inonius.net    endpoint URL(s), comma-separated
#   TEXTFILE_DIR=/tmp/sindan-metrics   output directory
#   INONIUS_CLI=./bin/inonius_v3cli    inonius_v3cli binary
#   SPEEDTEST_IF=                      optional interface (inonius_v3cli -i)
#   SPEEDTEST_TIMEOUT=180              per-endpoint timeout in seconds
#
# version 0.1

set -u

cd "$(dirname "$0")" || exit 1

ST_SRVS="${ST_SRVS:-https://api.inonius.net}"
TEXTFILE_DIR="${TEXTFILE_DIR:-/tmp/sindan-metrics}"
INONIUS_CLI="${INONIUS_CLI:-./bin/inonius_v3cli}"
SPEEDTEST_IF="${SPEEDTEST_IF:-}"
SPEEDTEST_TIMEOUT="${SPEEDTEST_TIMEOUT:-180}"
OUT="$TEXTFILE_DIR/sindan_speedtest.prom"

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq is required." 1>&2; exit 1; }
[ -x "$INONIUS_CLI" ] || { echo "ERROR: $INONIUS_CLI not found." 1>&2; exit 1; }
mkdir -p "$TEXTFILE_DIR" || exit 1

with_timeout() {
  if command -v timeout >/dev/null 2>&1; then
    timeout -k 5 "$@"
  else
    shift; "$@"
  fi
}

# Label escaping for the text exposition format.
esc() { local v=${1//\\/\\\\}; v=${v//\"/\\\"}; printf '%s' "${v//$'\n'/\\n}"; }

# jq: one inonius_v3cli JSON result -> tab-separated rows
#   result <ip_version> <server> <org> <timestamp> <download> <upload> <ping> <jitter>
#   mss    <ip_version> <mss>
# org and mss come from ipv<N>_info; a field inonius_v3cli did not report
# stays empty and its metric is not written.
read -r -d '' JQ_PROG <<'JQ'
. as $d
| ( $d.result[]?
    | (.speedtest_type // "" | ascii_downcase | ltrimstr("ipv")) as $v
    | ["result", $v, (.server // ""),
       ($d["ipv" + $v + "_info"].org // ""),
       (.timestamp // $d.timestamp // ""),
       (.download // ""), (.upload // ""), (.ping // ""), (.jitter // "")]
  ),
  ( ("4", "6") as $v
    | $d["ipv" + $v + "_info"].mss? // empty
    | ["mss", $v, .]
  )
| map(tostring) | join("\t")
JQ

start=$(date -u '+%s')
results=""; mss=""; status=""
for ep in ${ST_SRVS//,/ }; do
  args=(-e "$ep" --json)
  [ -n "$SPEEDTEST_IF" ] && args+=(-i "$SPEEDTEST_IF")
  ok=0
  if json=$(with_timeout "$SPEEDTEST_TIMEOUT" "$INONIUS_CLI" "${args[@]}" 2>/dev/null) \
     && rows=$(printf '%s' "$json" | jq -r "$JQ_PROG" 2>/dev/null) \
     && printf '%s\n' "$rows" | grep -q '^result'; then
    ok=1
    while IFS=$'\t' read -r kind v a b c d e f g; do
      case "$kind" in
        result) results+="$ep"$'\t'"$v"$'\t'"$a"$'\t'"$b"$'\t'"$c"$'\t'"$d"$'\t'"$e"$'\t'"$f"$'\t'"$g"$'\n' ;;
        mss)    mss+="$ep"$'\t'"$v"$'\t'"$a"$'\n' ;;
      esac
    done <<< "$rows"
  fi
  status+="$ep"$'\t'"$ok"$'\n'
done
duration=$(( $(date -u '+%s') - start ))

tmp=$(mktemp "$TEXTFILE_DIR/.sindan_speedtest.prom.XXXXXX") || exit 1
trap 'rm -f "$tmp"' EXIT

num() { [[ $1 =~ ^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$ ]]; }

{
  # Measurement series: this run's results, plus the previous file's series of
  # endpoints that failed now (kept unchanged).
  for m in download_mbps upload_mbps ping_ms jitter_ms timestamp_seconds mss; do
    case $m in
      download_mbps)     h="Download throughput of the latest iNonius speed test, as reported (Mbps)." ;;
      upload_mbps)       h="Upload throughput of the latest iNonius speed test, as reported (Mbps)." ;;
      ping_ms)           h="Ping of the latest iNonius speed test, as reported (ms)." ;;
      jitter_ms)         h="Jitter of the latest iNonius speed test, as reported (ms)." ;;
      timestamp_seconds) h="Unix time of the latest iNonius speed test result, as reported." ;;
      mss)               h="TCP MSS reported for the latest iNonius speed test." ;;
    esac
    name="sindan_speedtest_$m"
    lines=""
    if [ "$m" = mss ]; then
      while IFS=$'\t' read -r ep v val; do
        [ -n "$ep" ] && num "$val" || continue
        lines+="$name{endpoint=\"$(esc "$ep")\",ip_version=\"$(esc "$v")\"} $val"$'\n'
      done <<< "$mss"
    else
      while IFS=$'\t' read -r ep v server org ts dl ul ping jit; do
        [ -n "$ep" ] || continue
        case $m in
          download_mbps) val=$dl ;; upload_mbps) val=$ul ;;
          ping_ms) val=$ping ;; jitter_ms) val=$jit ;; timestamp_seconds) val=$ts ;;
        esac
        num "$val" || continue
        lines+="$name{endpoint=\"$(esc "$ep")\",ip_version=\"$(esc "$v")\",server=\"$(esc "$server")\",org=\"$(esc "$org")\"} $val"$'\n'
      done <<< "$results"
    fi
    while IFS=$'\t' read -r ep ok; do
      [ -n "$ep" ] && [ "$ok" = 0 ] || continue
      lines+=$(grep -F "$name{endpoint=\"$(esc "$ep")\"," "$OUT" 2>/dev/null)$'\n'
    done <<< "$status"
    lines=$(printf '%s' "$lines" | grep .)
    [ -n "$lines" ] || continue
    printf '# HELP %s %s\n# TYPE %s gauge\n%s\n' "$name" "$h" "$name" "$lines"
  done

  echo "# HELP sindan_speedtest_success 1 if the latest run against this endpoint returned results."
  echo "# TYPE sindan_speedtest_success gauge"
  while IFS=$'\t' read -r ep ok; do
    [ -n "$ep" ] && printf 'sindan_speedtest_success{endpoint="%s"} %s\n' "$(esc "$ep")" "$ok"
  done <<< "$status"
  echo "# HELP sindan_speedtest_run_timestamp_seconds Unix time the latest run started."
  echo "# TYPE sindan_speedtest_run_timestamp_seconds gauge"
  echo "sindan_speedtest_run_timestamp_seconds $start"
  echo "# HELP sindan_speedtest_run_duration_seconds Wall time of the latest run (all endpoints)."
  echo "# TYPE sindan_speedtest_run_duration_seconds gauge"
  echo "sindan_speedtest_run_duration_seconds $duration"
} > "$tmp" || exit 1

chmod 644 "$tmp"
mv -f "$tmp" "$OUT"
exit 0
