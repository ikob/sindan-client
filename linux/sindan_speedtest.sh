#!/bin/bash
# sindan_speedtest.sh
#
# SINDAN's iNonius speedtest alone, for hosts that run no SINDAN diagnosis
# (e.g. perfSONAR nodes): the ST_SRVS are measured bound to DEVNAME and to each
# of ST_EXTRA_DEVNAMES, at most once per ST_INTERVAL seconds, and kept as raw
# documents in ST_RAW_DIR (for metrics_push_agent.py PUSH_DOC_DIR) and/or
# exported as Prometheus textfile metrics in PROM_TEXTFILE_DIR/
# sindan_speedtest.prom (the same series as sindan.sh; label interface); at
# least one of the two. No SINDAN log is written, so there is nothing for
# sendlog.sh to send. Settings come from sindan.conf.
#
# Run it periodically (systemd timer, cron); ST_INTERVAL paces the tests.

# directory of the files shared by all platforms
COMMON_DIR=$(cd "$(dirname "$0")/../common" && pwd) || exit 1

cd "$(dirname "$0")" || exit 1
# shellcheck disable=SC1091
. ./sindan.conf
# shellcheck disable=SC1091
. "$COMMON_DIR"/sindan_funcb.sh
# shellcheck disable=SC1091
. ./sindan_func0.sh
# shellcheck disable=SC1091
. ./sindan_func1.sh
# shellcheck disable=SC1091
. "$COMMON_DIR"/sindan_func6.sh

for param in DEVNAME ST_SRVS; do
  if [ -z "$(eval echo '$'$param)" ]; then
    echo "ERROR: $param is null in configuration file." 1>&2
    exit 1
  fi
done
if [ -z "${ST_RAW_DIR:-}" ] && [ -z "${PROM_TEXTFILE_DIR:-}" ]; then
  echo "ERROR: ST_RAW_DIR and PROM_TEXTFILE_DIR are null in configuration file." 1>&2
  exit 1
fi
if [ ! -x ./bin/inonius_v3cli ]; then
  echo "ERROR: ./bin/inonius_v3cli is not found (see install.sh)." 1>&2
  exit 1
fi

speedtest_due || exit 0

for dev in $DEVNAME $(echo "${ST_EXTRA_DEVNAMES:-}" | sed 's/,/ /g'); do
  for target in $(echo "$ST_SRVS" | sed 's/,/ /g'); do
    speedtest_dev_allowed "$target" "$dev" || continue
    cmdset_speedtest_dev "$target" "$dev"
  done
done
exit 0
