#!/bin/bash
# sindan_func6.sh

## Application Layer functions

# Options that bind a test to the target interface (BIND_DEVNAME=yes); the
# platform defines bind_opts, others measure along the routing table.
if ! declare -F bind_opts > /dev/null; then
  function bind_opts() { :; }
fi

# Do curl command to the target URL.
# do_curl <version> <target_url>
function do_curl() {
  if [ $# -ne 2 ]; then
    echo "ERROR: do_curl <version> <target_url>." 1>&2
    return 1
  fi
  if [ "$1" != 4 ] && [ "$1" != 6 ]; then
    echo "ERROR: <version> must be 4 or 6." 1>&2
    return 9
  fi
  # shellcheck disable=SC2046
  curl -"$1" $(bind_opts curl "$1") -L --connect-timeout 5		\
       --write-out %{http_code} --silent --output /dev/null "$2"
  return $?
}

# Check HTTP process to the target URL.
# cmdset_http <layer> <version> <target_type> <target_url> <count>
function cmdset_http() {
  if [ $# -ne 5 ]; then
    echo "ERROR: cmdset_http <layer> <version> <target_type>"		\
         "<target_url> <count>." 1>&2
    return 1
  fi
  local layer=$1 ver=$2 type=$3 target=$4 count=$5
  local ipv result string http_ans
  ipv=IPv${ver}
  result=$FAIL
  string=" curl to external server: $target by $ipv"
  if http_ans=$(do_curl "$ver" "$target"); then
    result=$SUCCESS
  else
    stat=$?
  fi
  write_json "$layer" "$ipv" "v${ver}http_${type}" "$result" "$target"	\
             "$http_ans" "$count"
  if [ "$result" = "$SUCCESS" ]; then
    string="$string\n  status: ok, http status code: $http_ans"
  else
    string="$string\n  status: ng ($stat)"
  fi
  if [ "$VERBOSE" = "yes" ]; then
    echo -e "$string"
  fi
}

# Do ssh-keyscan to the target server.
# do_sshkeyscan <version> <target> <key_type>
function do_sshkeyscan() {
  if [ $# -ne 3 ]; then
    echo "ERROR: do_sshkeyscan <version> <target> <key_type>." 1>&2
    return 1
  fi
  # ssh-keyscan cannot be bound to an interface (BIND_DEVNAME): it follows
  # the routing table.
  ssh-keyscan -"$1" -T 5 -t "$3" "$2" 2>/dev/null
  return $?
}

# Check the state of the ssh key on the target server.
# cmdset_ssh <layer> <version> <target_type> <target_str> <count>
function cmdset_ssh() {
  if [ $# -ne 5 ]; then
    echo "ERROR: cmdset_ssh <layer> <version> <target_type>"		\
         "<target_str> <count>." 1>&2
    return 1
  fi
  local layer=$1 ver=$2 type=$3 str=$4 count=$5
  local ipv target key_type result string ssh_ans
  ipv=IPv${ver}
  target=$(echo "$str" | awk -F_ '{print $1}')
  key_type=$(echo "$str" | awk -F_ '{print $2}')
  result=$FAIL
  string=" sshkeyscan to external server: $target by $ipv"
  if ssh_ans=$(do_sshkeyscan "$ver" "$target" "$key_type"); then
    result=$SUCCESS
  else
    stat=$?
  fi
  write_json "$layer" "$ipv" "v${ver}ssh_${type}" "$result" "$target"  \
             "$ssh_ans" "$count"
  if [ "$result" = "$SUCCESS" ]; then
    string="$string\n  status: ok"
  else
    string="$string\n  status: ng ($stat)"
  fi
  if [ "$VERBOSE" = "yes" ]; then
    echo -e "$string"
  fi
}

# Do port scan to the target server.
# do_portscan <verson> <target> <port>
function do_portscan() {
  if [ $# -ne 3 ]; then
    echo "ERROR: do_portscan <verson> <target> <port>." 1>&2
    return 1
  fi
  case "$1" in
    "4" ) # shellcheck disable=SC2046
          nc -zv4 $(bind_opts nc 4) -w1 "$2" "$3" 2>&1 ; return $? ;;
    "6" ) # shellcheck disable=SC2046
          nc -zv6 $(bind_opts nc 6) -w1 "$2" "$3" 2>&1 ; return $? ;;
    * ) echo "ERROR: <version> must be 4 or 6." 1>&2; return 9 ;;
  esac
}

# Check the state of the port scan result to the target server.
# cmdset_portscan <layer> <version> <target_type> <target_addr> \
#                 <target_port> <count>
function cmdset_portscan() {
  if [ $# -ne 6 ]; then
    echo "ERROR: cmdset_portscan <layer> <version> <target_type>"	\
         "<target_addr> <target_port> <count>." 1>&2
    return 1
  fi
  local layer=$1 ver=$2 type=$3 target=$4 port=$5 count=$6
  local ipv result string ps_ans
  ipv="IPv${ver}"
  result=$FAIL
  string=" portscan to external server: $target:$port by $ipv"
  if ps_ans=$(do_portscan "$ver" "$target" "$port"); then
    result=$SUCCESS
  else
    stat=$?
  fi
  write_json "$layer" "$ipv" "v${ver}portscan_${port}" "$result"	\
             "$target" "$ps_ans" "$count"
  if [ "$result" = "$SUCCESS" ]; then
    string="$string\n  status: ok"
  else
    string="$string\n  status: ng ($stat)"
  fi
  if [ "$VERBOSE" = "yes" ]; then
    echo -e "$string"
  fi
}

# Wi-Fi lock (with_wlan_lock) is defined in linux/sindan_func1.sh; on other
# platforms the command just runs.
if ! declare -F with_wlan_lock > /dev/null; then
  function with_wlan_lock() {
    shift
    "$@"
  }
fi

# Size of the byte-count windows for an interface, from ST_WINDOW_BYTES
# (default "1048576"): a default and/or <interface>=<bytes> pairs separated by
# spaces, e.g. "1048576 enp129s0f0np0=10485760". Prints nothing when unset
# for that interface (the client's own default).
# speedtest_window_bytes [<devname>]
function speedtest_window_bytes() {
  local dev=${1:-${DEVNAME:-}} w def="" val=""
  for w in ${ST_WINDOW_BYTES-1048576}; do
    case "$w" in
      *=*) [ -n "$dev" ] && [ "${w%%=*}" = "$dev" ] && val=${w#*=} ;;
      *) def=$w ;;
    esac
  done
  printf '%s' "${val:-$def}"
}

# Extra inonius_v3cli arguments for one endpoint, from ST_SRV_ARGS:
# "<url>|<arguments>" entries separated by ";", e.g.
# "https://st.example:8443/|-k --ipv4-endpoint https://st.example:8443/v4".
# Prints nothing for an endpoint without an entry.
# speedtest_srv_args <url>
function speedtest_srv_args() {
  local e IFS=';'
  for e in ${ST_SRV_ARGS-}; do
    e="${e#"${e%%[![:space:]]*}"}"
    [ "${e%%|*}" = "$1" ] && { printf '%s' "${e#*|}"; return 0; }
  done
}

# The name of an endpoint for the label meta.labels.target, from
# ST_SRV_TARGETS: <url>=<name> pairs separated by spaces, e.g.
# "https://api.inonius.net/=inonius https://st.example:8443/=internal".
# Prints nothing for an endpoint without a name (no label).
# speedtest_target <url>
function speedtest_target() {
  local e
  for e in ${ST_SRV_TARGETS-}; do
    [ "${e%=*}" = "$1" ] && { printf '%s' "${e##*=}"; return 0; }
  done
}

# Whether an endpoint is measured over an interface, from ST_SRV_DEVNAMES:
# <url>=<dev>[,<dev>...] pairs separated by spaces, e.g.
# "https://st.example:8443/=enp65s0f0" (that endpoint over enp65s0f0 only).
# An endpoint without a pair is measured over every interface.
# speedtest_dev_allowed <url> <devname>
function speedtest_dev_allowed() {
  local e d
  for e in ${ST_SRV_DEVNAMES-}; do
    if [ "${e%=*}" = "$1" ]; then
      for d in $(echo "${e##*=}" | sed 's/,/ /g'); do
        [ "$d" = "$2" ] && return 0
      done
      return 1
    fi
  done
  return 0
}

# Do iNonius speedtest to the target URL using inonius_v3cli, bound to the
# given interface when one is given (default: the routing table decides),
# with the endpoint's extra arguments from ST_SRV_ARGS.
# The byte-count windows are speedtest_window_bytes long when the client
# records them (the ant fork has --window-bytes; others run without).
# do_speedtest <target_url> [<devname>]
function do_speedtest() {
  if [ $# -lt 1 ] || [ $# -gt 2 ]; then
    echo "ERROR: do_speedtest <target_url> [<devname>]." 1>&2
    return 1
  fi
  local wb=() xa=() n
  n=$(speedtest_window_bytes "${2:-}")
  if [[ $n =~ ^[0-9]+$ ]] &&
     ./bin/inonius_v3cli --help 2>&1 | grep -q -e '--window-bytes'; then
    wb=(--window-bytes "$n")
  fi
  read -r -a xa <<< "$(speedtest_srv_args "$1")"
  if [ -n "${2:-}" ]; then
    ./bin/inonius_v3cli -e "$1" -i "$2" ${xa[@]+"${xa[@]}"} ${wb[@]+"${wb[@]}"} --json
  else
    ./bin/inonius_v3cli -e "$1" ${xa[@]+"${xa[@]}"} ${wb[@]+"${wb[@]}"} --json
  fi
  return $?
}

# Get data from the result of iNonius speedtest.
# require do_speedtest() data from STDIN.
function get_speedtest_data() {
  if [ $# -ne 2 ]; then
    echo "ERROR: get_speedtest_data <version> <type>." 1>&2
    return 1
  fi
  case $1 in
    "4" ) key="ipv4_available"; type="IPv4" ;;
    "6" ) key="ipv6_available"; type="IPv6" ;;
    * ) echo "ERROR: <version> must be 4 or 6." 1>&2; return 9 ;;
  esac
  case $2 in
    "d" ) field="download" ;;
    "u" ) field="upload" ;;
    "p" ) field="ping" ;;
    "j" ) field="jitter" ;;
    * ) echo "ERROR: <type> must be d, u, p or j." 1>&2; return 9 ;;
  esac
  jq -r --arg key "$key" --arg type "$type" --arg field "$field"	\
    'if .[$key] then (.result[]						|
     select(.speedtest_type == $type)					|
     .[$field]) else empty end'
  return $?
}

# Get session data from the result of iNonius speedtest.
# require do_speedtest() data from STDIN.
function get_speedtest_sess() {
  if [ $# -ne 2 ]; then
    echo "ERROR: get_speedtest_sess <version> <type>." 1>&2
    return 1
  fi
  case $1 in
    "4" ) key="ipv4_available"; type="ipv4_info" ;;
    "6" ) key="ipv6_available"; type="ipv6_info" ;;
    * ) echo "ERROR: <version> must be 4 or 6." 1>&2; return 9 ;;
  esac
  case $2 in
    "t" ) jq .timestamp; return $? ;;
    "i" ) field="ip" ;;
    "p" ) field="port" ;;
    "o" ) field="org" ;;
    "m" ) field="mss" ;;
    * ) echo "ERROR: <type> must be t, i, p, o or m." 1>&2; return 9 ;;
  esac
  jq -r --arg key "$key" --arg type "$type" --arg field "$field"	\
    'if .[$key] == true then .[$type][$field] else empty end'
  return $?
}

# Check the state of iNonius speedtest result to the target URL.
# cmdset_speedtest <layer> <version> <target_type> \
#                  <target_url> <count>
function cmdset_speedtest() {
  if [ $# -ne 5 ]; then
      echo "ERROR: cmdset_speedtest <layer> <version> <target_type>"	\
           "<target_url> <count>." 1>&2
    return 1
  fi
  local layer=$1 pver=$2 type=$3 target=$4 count=$5
  local ver ipv result string speedtest_ans stat prefix link=""
  result=$FAIL
  string=" speedtest to external server: $target by $pver"
  [ -n "${DEVNAME:-}" ] && link=$(get_link_snapshot "$DEVNAME")
  # Bound to DEVNAME with BIND_DEVNAME=yes, like the other tests.
  local bind_dev=""
  [ "${BIND_DEVNAME:-no}" = "yes" ] && bind_dev=${DEVNAME:-}
  # shellcheck disable=SC2086
  if speedtest_ans=$(with_wlan_lock "${DEVNAME:-}" do_speedtest "$target" $bind_dev); then
    result=$SUCCESS
  else
    stat=$?
  fi
  if [ "$result" = "$SUCCESS" ]; then
    string="$string\n  status: ok"
    write_json "$layer" "$pver" speedtest "$result" "$target"		\
               "$speedtest_ans" "$count"
    for ver in 4 6; do
      prefix="v${ver}speedtest"
      ipv="IPv${ver}"
      for code in "p rtt ms" "j jitter ms" "d download Mbps" "u upload Mbps"; do
        IFS=" " read -r key suffix unit <<< "$code"
        value=$(get_speedtest_data "$ver" "$key" <<< "$speedtest_ans") && {
          write_json "$layer" "$ipv" "${prefix}_${suffix}" "$INFO"	\
                     "$target" "$value" "$count"
          case "$key" in
            p) name="RTT" ;;
            j) name="Jitter" ;;
            d) name="Download" ;;
            u) name="Upload" ;;
          esac
          string="$string\n  $ipv $name: $value $unit"
        }
      done
      for code in "t time" "i ip" "p port" "o org" "m mss"; do
        IFS=" " read -r key suffix <<< "$code"
        value=$(get_speedtest_sess "$ver" "$key" <<< "$speedtest_ans") && {
          write_json "$layer" "$ipv" "${prefix}_${suffix}" "$INFO"	\
                     "$target" "$value" "$count"
          case "$key" in
            t) name="Timestamp" ;;
            i) name="IP address" ;;
            p) name="Port number" ;;
            o) name="ISP" ;;
            m) name="MSS" ;;
          esac
          string="$string\n  $ipv $name: $value"
        }
      done
    done
  else
    string="$string\n  status: ng ($stat)"
  fi
  if [ -n "${PROM_TEXTFILE_DIR:-}" ]; then
    write_speedtest_metrics "$target" "${DEVNAME:-}" "$result" "$speedtest_ans" "$link"
  fi
  if [ -n "${ST_RAW_DIR:-}" ]; then
    local link_after=""
    [ -n "${DEVNAME:-}" ] && link_after=$(get_link_snapshot "$DEVNAME")
    if [ "$result" = "$SUCCESS" ]; then
      write_speedtest_raw "$target" "${DEVNAME:-}" "$speedtest_ans" "$link" "$link_after"
    else
      write_speedtest_raw_failure "$target" "${DEVNAME:-}" "${stat:-1}" "$link" "$link_after"
    fi
  fi
  if [ "$VERBOSE" = "yes" ]; then
    echo -e "$string"
  fi
}

# Link-layer state of an interface just before a speedtest, as one line of
# raw values separated by \x1f (unit separator, so empty fields stay
# distinct; a field is empty when not applicable or unknown):
#   <ssid> <bssid> <freq MHz> <signal dBm> <tx bitrate Mbps> <rx bitrate Mbps> <speed Mbps>
# Wi-Fi from `iw dev <dev> link`; speed is the sysfs link speed (Ethernet).
# get_link_snapshot <devname>
function get_link_snapshot() {
  local dev=$1 ssid="" bssid="" freq="" sig="" tx="" rx="" speed=""
  if [ -d "/sys/class/net/$dev/wireless" ]; then
    IFS=$'\x1f' read -r ssid bssid freq sig tx rx < <(iw dev "$dev" link 2>/dev/null |
      awk '/^Connected to/ { b = $3 }
           /^[ \t]*SSID:/ { sub(/^[ \t]*SSID: /, ""); s = $0 }
           /^[ \t]*freq:/ { f = $2 }
           /^[ \t]*signal:/ { g = $2 }
           /^[ \t]*tx bitrate:/ { t = $3 }
           /^[ \t]*rx bitrate:/ { r = $3 }
           END { printf "%s\037%s\037%s\037%s\037%s\037%s\n", s, b, f, g, t, r }')
  fi
  speed=$(cat "/sys/class/net/$dev/speed" 2>/dev/null)
  # A container whose /sys is not of its network namespace (podman with a
  # user namespace shows the host's) has no $dev there: ask ethtool, which
  # needs no privilege to read the link settings.
  [ -n "$speed" ] || speed=$(ethtool "$dev" 2>/dev/null |
    sed -n 's/^[[:space:]]*Speed: \([0-9]*\)Mb\/s$/\1/p')
  [[ $speed =~ ^[0-9]+$ ]] && [ "$speed" -gt 0 ] || speed=""
  printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\n' "$ssid" "$bssid" "$freq" "$sig" "$tx" "$rx" "$speed"
}

# iNonius speedtest to the target URL bound to an additional interface
# (ST_EXTRA_DEVNAMES), e.g. a measurement-only Wi-Fi beside the diagnosed
# link. Exported as metrics only; the SINDAN logs are not touched.
# cmdset_speedtest_dev <target_url> <devname>
function cmdset_speedtest_dev() {
  if [ $# -ne 2 ]; then
    echo "ERROR: cmdset_speedtest_dev <target_url> <devname>." 1>&2
    return 1
  fi
  local target=$1 dev=$2 result=$FAIL speedtest_ans stat=0 link
  link=$(get_link_snapshot "$dev")
  if speedtest_ans=$(with_wlan_lock "$dev" do_speedtest "$target" "$dev"); then
    result=$SUCCESS
  else
    stat=$?
  fi
  if [ -n "${PROM_TEXTFILE_DIR:-}" ]; then
    write_speedtest_metrics "$target" "$dev" "$result" "$speedtest_ans" "$link"
  fi
  if [ -n "${ST_RAW_DIR:-}" ]; then
    local link_after
    link_after=$(get_link_snapshot "$dev")
    if [ "$result" = "$SUCCESS" ]; then
      write_speedtest_raw "$target" "$dev" "$speedtest_ans" "$link" "$link_after"
    else
      write_speedtest_raw_failure "$target" "$dev" "$stat" "$link" "$link_after"
    fi
  fi
  if [ "$VERBOSE" = "yes" ]; then
    if [ "$result" = "$SUCCESS" ]; then
      echo " speedtest to external server: $target via $dev: ok"
    else
      echo " speedtest to external server: $target via $dev: ng ($stat)"
    fi
  fi
}

# Whether a speedtest is due: always when ST_INTERVAL is unset or 0, else at
# most once per ST_INTERVAL seconds (the time of the last attempt is kept in
# ST_STAMPFILE). sindan.sh runs every few minutes; a speedtest loads the link.
# speedtest_due
function speedtest_due() {
  local interval=${ST_INTERVAL:-0} stamp=${ST_STAMPFILE:-/tmp/sindan_speedtest.stamp}
  local now last
  [ "$interval" -gt 0 ] 2>/dev/null || return 0
  now=$(date +%s)
  last=$(cat "$stamp" 2>/dev/null)
  [[ $last =~ ^[0-9]+$ ]] || last=0
  [ $(( now - last )) -ge "$interval" ] || return 1
  echo "$now" > "$stamp"
  return 0
}

# A get_link_snapshot line as a JSON object of the known values (ssid, bssid,
# speed_mbps, tx/rx_bitrate_mbps, signal_dbm, frequency_mhz); {} when none.
# link_json [<link>]
function link_json() {
  local s b f g t r p
  IFS=$'\x1f' read -r s b f g t r p <<< "${1:-}"
  jq -n -c --arg ssid "$s" --arg bssid "$b" --arg freq "$f" --arg sig "$g" \
        --arg tx "$t" --arg rx "$r" --arg speed "$p" '
    def num: if test("^-?[0-9.]+$") then tonumber else null end;
    {ssid: $ssid, bssid: $bssid, speed_mbps: ($speed | num),
     tx_bitrate_mbps: ($tx | num), rx_bitrate_mbps: ($rx | num),
     signal_dbm: ($sig | num), frequency_mhz: ($freq | num)}
    | with_entries(select(.value != null and .value != ""))' 2>/dev/null || echo '{}'
}

# Keep the iNonius speedtest result of one endpoint and interface as raw
# documents, one JSON file per IP version in ${ST_RAW_DIR}, for a shipper
# (metrics_push_agent.py PUSH_DOC_DIR) to send as they are: the result as
# reported, the byte-count windows of the download and upload when the client
# records them (inonius_v3cli --window-bytes, the ant fork), and the labels of
# the sindan_speedtest_* series (meta.labels). File names start with the test
# time so they sort in test order. result.success is true; a failed test
# leaves one document without an IP version (write_speedtest_raw_failure).
# Files older than ST_RAW_KEEP_DAYS (default 7) are removed: the shipper has
# had that long to send them. <link> is get_link_snapshot before the test
# (labels ssid/bssid, field link), <link after> the same right after it
# (field link_after: Wi-Fi rates adapt to the load, so the idle values before
# the test understate the link; a changed bssid shows a roam).
# write_speedtest_raw <endpoint> <interface> <inonius json> [<link> [<link after>]]
function write_speedtest_raw() {
  if [ $# -lt 3 ]; then
    echo "ERROR: write_speedtest_raw <endpoint> <interface> <json> [<link> [<link after>]]." 1>&2
    return 1
  fi
  local ep=$1 dev=$2 json=$3 link=${4:-} dir=$ST_RAW_DIR after="{}"
  local lssid lbssid lfreq lsig ltx lrx lspeed v name tmp target
  target=$(speedtest_target "$ep")
  [ -n "${5:-}" ] && after=$(link_json "$5")
  IFS=$'\x1f' read -r lssid lbssid lfreq lsig ltx lrx lspeed <<< "$link"
  mkdir -p "$dir" || return 1
  find "$dir" -maxdepth 1 -name '*.json' -mtime +"${ST_RAW_KEEP_DAYS:-7}" -delete 2>/dev/null
  for v in 4 6; do
    # name: <test unix time>-<interface>-ipv<v>.json
    name=$(jq -r --arg v "$v" '
      . as $d | [$d.result[]? | select((.speedtest_type // "" | ascii_downcase) == "ipv" + $v)][0]
      // empty | (.timestamp // $d.timestamp // 0 | tostring)' <<< "$json" 2>/dev/null)
    [[ $name =~ ^[0-9]+$ ]] || continue
    name="$dir/$name-$dev-ipv$v.json"
    tmp=$(mktemp "$dir/.raw.XXXXXX") || return 1
    if jq -c --arg v "$v" --arg ep "$ep" --arg dev "$dev" --arg target "$target" --argjson after "$after" \
          --arg ssid "$lssid" --arg bssid "$lbssid" --arg freq "$lfreq" \
          --arg sig "$lsig" --arg tx "$ltx" --arg rx "$lrx" --arg speed "$lspeed" '
        def num: if test("^-?[0-9.]+$") then tonumber else null end;
        . as $d | ("ipv" + $v) as $k
        | [$d.result[]? | select((.speedtest_type // "" | ascii_downcase) == $k)][0] as $r
        | {"@timestamp": (($r.timestamp // $d.timestamp) | todate),
           type: "sindan_speedtest_raw",
           meta: {labels: ({endpoint: $ep, interface: $dev, ip_version: $v,
                            server: ($r.server // ""), org: ($d[$k + "_info"].org // ""),
                            ssid: $ssid, bssid: $bssid}
                           + (if $target != "" then {target: $target} else {} end))},
           result: ({success: true, timestamp: $r.timestamp, download_mbps: $r.download,
                     upload_mbps: $r.upload, ping_ms: $r.ping, jitter_ms: $r.jitter,
                     mss: $d[$k + "_info"].mss} | with_entries(select(.value != null))),
           link: ({speed_mbps: ($speed | num), tx_bitrate_mbps: ($tx | num),
                   rx_bitrate_mbps: ($rx | num), signal_dbm: ($sig | num),
                   frequency_mhz: ($freq | num)} | with_entries(select(.value != null)))}
        + (if ($after | length) > 0 then {link_after: $after} else {} end)
        + (if $r.windows then {windows: $r.windows} else {} end)' \
          <<< "$json" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
      chmod 0644 "$tmp"
      mv -f "$tmp" "$name"
    else
      rm -f "$tmp"
    fi
  done
}

# A failed speedtest as one raw document in ${ST_RAW_DIR}, next to those of
# write_speedtest_raw: the time of the attempt, the labels without an IP
# version (no result says which), result.success false and the exit status
# of inonius_v3cli, and the link before (and after) the test.
# write_speedtest_raw_failure <endpoint> <interface> <exit status> [<link> [<link after>]]
function write_speedtest_raw_failure() {
  if [ $# -lt 3 ]; then
    echo "ERROR: write_speedtest_raw_failure <endpoint> <interface> <status> [<link> [<link after>]]." 1>&2
    return 1
  fi
  local ep=$1 dev=$2 st=$3 link=${4:-} dir=$ST_RAW_DIR after="{}"
  local lssid lbssid lfreq lsig ltx lrx lspeed now tmp target
  target=$(speedtest_target "$ep")
  [ -n "${5:-}" ] && after=$(link_json "$5")
  IFS=$'\x1f' read -r lssid lbssid lfreq lsig ltx lrx lspeed <<< "$link"
  mkdir -p "$dir" || return 1
  find "$dir" -maxdepth 1 -name '*.json' -mtime +"${ST_RAW_KEEP_DAYS:-7}" -delete 2>/dev/null
  now=$(date +%s)
  tmp=$(mktemp "$dir/.raw.XXXXXX") || return 1
  if jq -n -c --argjson now "$now" --arg st "$st" --arg ep "$ep" --arg dev "$dev" --arg target "$target" --argjson after "$after" \
        --arg ssid "$lssid" --arg bssid "$lbssid" --arg freq "$lfreq" \
        --arg sig "$lsig" --arg tx "$ltx" --arg rx "$lrx" --arg speed "$lspeed" '
      def num: if test("^-?[0-9.]+$") then tonumber else null end;
      {"@timestamp": ($now | todate),
       type: "sindan_speedtest_raw",
       meta: {labels: ({endpoint: $ep, interface: $dev, ssid: $ssid, bssid: $bssid}
                       + (if $target != "" then {target: $target} else {} end))},
       result: ({success: false, timestamp: $now, exit_status: ($st | num)}
                | with_entries(select(.value != null))),
       link: ({speed_mbps: ($speed | num), tx_bitrate_mbps: ($tx | num),
               rx_bitrate_mbps: ($rx | num), signal_dbm: ($sig | num),
               frequency_mhz: ($freq | num)} | with_entries(select(.value != null)))}
      + (if ($after | length) > 0 then {link_after: $after} else {} end)' \
        > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    chmod 0644 "$tmp"
    mv -f "$tmp" "$dir/$now-$dev-failed.json"
  else
    rm -f "$tmp"
  fi
}

# Escape a Prometheus label value.
# prom_esc <value>
function prom_esc() {
  local v=${1//\\/\\\\}
  v=${v//\"/\\\"}
  printf '%s' "${v//$'\n'/\\n}"
}

# Export the iNonius speedtest result of one endpoint and interface as
# Prometheus textfile metrics in ${PROM_TEXTFILE_DIR}/sindan_speedtest.prom
# (node_exporter textfile collector format), merged with the other
# endpoint/interface pairs already in the file. <interface> is the label
# value: DEVNAME for SINDAN's own run (not bound, the routing table decides),
# the bound device for ST_EXTRA_DEVNAMES runs.
# Values are as inonius_v3cli reports them (Mbps, ms). Samples take the scrape
# time, so the measurement time is sindan_speedtest_timestamp_seconds. When
# the test failed, this pair's previous values are kept and only
# sindan_speedtest_success drops to 0.
# <link> is get_link_snapshot of the interface taken before the test: its
# ssid/bssid become labels of the result and link series, its numbers the
# sindan_speedtest_link_* series (only the values that are known).
# write_speedtest_metrics <endpoint> <interface> <result> [<inonius json> [<link>]]
function write_speedtest_metrics() {
  if [ $# -lt 3 ]; then
    echo "ERROR: write_speedtest_metrics <endpoint> <interface> <result> [<json> [<link>]]." 1>&2
    return 1
  fi
  local ep=$1 res=$3 json=${4:-} link=${5:-}
  local dir=$PROM_TEXTFILE_DIR out eep key ok=0 now rows lines l lk tmp
  local kind v a b c d e f g
  local lssid lbssid lfreq lsig ltx lrx lspeed
  IFS=$'\x1f' read -r lssid lbssid lfreq lsig ltx lrx lspeed <<< "$link"
  lk="ssid=\"$(prom_esc "$lssid")\",bssid=\"$(prom_esc "$lbssid")\""
  out="$dir/sindan_speedtest.prom"
  eep=$(prom_esc "$ep")
  key="endpoint=\"$eep\",interface=\"$(prom_esc "$2")\""
  now=$(date +%s)
  mkdir -p "$dir" || return 1
  [ "$res" = "$SUCCESS" ] && ok=1

  # Series of the other endpoint/interface pairs, unchanged (series written
  # before the interface label existed are dropped).
  lines=$(grep -v '^#' "$out" 2>/dev/null | grep -F ',interface="' |
          grep -v -F "{$key")$'\n'
  if [ "$ok" = 1 ]; then
    # result <ipver> <server> <org> <timestamp> <download> <upload> <ping> <jitter>
    # mss    <ipver> <mss>
    rows=$(jq -r '
      . as $d
      | ( $d.result[]?
          | (.speedtest_type // "" | ascii_downcase | ltrimstr("ipv")) as $v
          | ["result", $v, (.server // ""), ($d["ipv" + $v + "_info"].org // ""),
             (.timestamp // $d.timestamp // ""), (.download // ""),
             (.upload // ""), (.ping // ""), (.jitter // "")] ),
        ( ("4", "6") as $v | $d["ipv" + $v + "_info"].mss? // empty
          | ["mss", $v, .] )
      | map(tostring) | join("\t")' <<< "$json" 2>/dev/null)
    while IFS=$'\t' read -r kind v a b c d e f g; do
      case "$kind" in
        result)
          l="$key,ip_version=\"$(prom_esc "$v")\",server=\"$(prom_esc "$a")\",org=\"$(prom_esc "$b")\",$lk"
          [[ $d =~ ^-?[0-9.eE+]+$ ]] && lines+="sindan_speedtest_download_mbps{$l} $d"$'\n'
          [[ $e =~ ^-?[0-9.eE+]+$ ]] && lines+="sindan_speedtest_upload_mbps{$l} $e"$'\n'
          [[ $f =~ ^-?[0-9.eE+]+$ ]] && lines+="sindan_speedtest_ping_ms{$l} $f"$'\n'
          [[ $g =~ ^-?[0-9.eE+]+$ ]] && lines+="sindan_speedtest_jitter_ms{$l} $g"$'\n'
          [[ $c =~ ^[0-9]+$ ]] && lines+="sindan_speedtest_timestamp_seconds{$l} $c"$'\n'
          ;;
        mss)
          [[ $a =~ ^[0-9]+$ ]] && \
            lines+="sindan_speedtest_mss{$key,ip_version=\"$(prom_esc "$v")\"} $a"$'\n'
          ;;
      esac
    done <<< "$rows"
    l="$key,$lk"
    [[ $lspeed =~ ^[0-9.]+$ ]] && lines+="sindan_speedtest_link_speed_mbps{$l} $lspeed"$'\n'
    [[ $ltx =~ ^[0-9.]+$ ]] && lines+="sindan_speedtest_link_tx_bitrate_mbps{$l} $ltx"$'\n'
    [[ $lrx =~ ^[0-9.]+$ ]] && lines+="sindan_speedtest_link_rx_bitrate_mbps{$l} $lrx"$'\n'
    [[ $lsig =~ ^-?[0-9.]+$ ]] && lines+="sindan_speedtest_link_signal_dbm{$l} $lsig"$'\n'
    [[ $lfreq =~ ^[0-9.]+$ ]] && lines+="sindan_speedtest_link_frequency_mhz{$l} $lfreq"$'\n'
  else
    # Keep this pair's previous measurement series.
    lines+=$(grep -v '^#' "$out" 2>/dev/null | grep -F "{$key" |
             grep -v -e '^sindan_speedtest_success{' \
                     -e '^sindan_speedtest_last_run_timestamp_seconds{')$'\n'
  fi
  lines+="sindan_speedtest_success{$key} $ok"$'\n'
  lines+="sindan_speedtest_last_run_timestamp_seconds{$key} $now"$'\n'

  tmp=$(mktemp "$dir/.sindan_speedtest.prom.XXXXXX") || return 1
  printf '%s' "$lines" | grep . | LC_ALL=C sort -s -t'{' -k1,1 | awk -F'{' '
    BEGIN {
      h["sindan_speedtest_download_mbps"]="Download throughput of the latest iNonius speedtest, as reported (Mbps)."
      h["sindan_speedtest_upload_mbps"]="Upload throughput of the latest iNonius speedtest, as reported (Mbps)."
      h["sindan_speedtest_ping_ms"]="Ping of the latest iNonius speedtest, as reported (ms)."
      h["sindan_speedtest_jitter_ms"]="Jitter of the latest iNonius speedtest, as reported (ms)."
      h["sindan_speedtest_timestamp_seconds"]="Unix time of the latest iNonius speedtest result, as reported."
      h["sindan_speedtest_mss"]="TCP MSS reported for the latest iNonius speedtest."
      h["sindan_speedtest_link_speed_mbps"]="Link speed of the interface (sysfs) before the latest iNonius speedtest (Mbps)."
      h["sindan_speedtest_link_tx_bitrate_mbps"]="Wi-Fi tx bitrate (iw link) before the latest iNonius speedtest (Mbps)."
      h["sindan_speedtest_link_rx_bitrate_mbps"]="Wi-Fi rx bitrate (iw link) before the latest iNonius speedtest (Mbps)."
      h["sindan_speedtest_link_signal_dbm"]="Wi-Fi signal (iw link) before the latest iNonius speedtest (dBm)."
      h["sindan_speedtest_link_frequency_mhz"]="Wi-Fi frequency (iw link) before the latest iNonius speedtest (MHz)."
      h["sindan_speedtest_success"]="1 if the latest iNonius speedtest against this endpoint over this interface returned results."
      h["sindan_speedtest_last_run_timestamp_seconds"]="Unix time of the latest iNonius speedtest attempt against this endpoint over this interface."
    }
    $1 != name { name = $1; printf "# HELP %s %s\n# TYPE %s gauge\n", name, h[name], name }
    { print }' > "$tmp" || { rm -f "$tmp"; return 1; }
  chmod 644 "$tmp"
  mv -f "$tmp" "$out"
}

