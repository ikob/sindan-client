#!/bin/bash
# Tests for BIND_DEVNAME (tests bound to DEVNAME), NAMESERVERS_FILE and
# DHCP4_LEASE_FILE: measuring on an interface that is not the default route.

. "$(dirname "$0")/lib.sh"

linux_only() { grep -q 'function bind_opts' "$SINDAN_DIR/sindan_func1.sh" || skip "Linux only"; }

# Shims that record their arguments; ip prints one global address.
setup_bind() {
  linux_only
  load_funcs funcb func1 func3 func4 func5 func6
  for c in ping ping6 curl dig nc traceroute traceroute6; do
    make_shim "$c" "printf '%s\n' \"\$*\" >> \"\$T/calls.$c\""
  done
  make_shim timeout 'shift 2; "$@"'
  make_shim ip 'case "$*" in
  *-4*) echo "3: wlan0    inet 192.0.2.5/24 brd 192.0.2.255 scope global wlan0" ;;
  *-6*) echo "3: wlan0    inet6 2001:db8::5/64 scope global" ;;
esac'
  DEVNAME=wlan0
}

test_without_bind_the_commands_are_unchanged() {
  setup_bind
  BIND_DEVNAME=no
  do_ping 4 192.0.2.1 > /dev/null
  do_curl 4 http://www.example/ > /dev/null
  do_dnslookup 192.0.2.53 A www.example > /dev/null
  assert_eq "-i 0.2 -c 10 192.0.2.1" "$(cat "$T/calls.ping")" "ping"
  assert_not_contains "$(cat "$T/calls.curl")" "--interface" "curl"
  assert_eq "@192.0.2.53 www.example A +time=1" "$(cat "$T/calls.dig")" "dig"
}

test_ping_curl_and_traceroute_are_bound_to_the_interface() {
  setup_bind
  BIND_DEVNAME=yes
  do_ping 4 192.0.2.1 > /dev/null
  do_ping 6 2001:db8::1 > /dev/null
  do_curl 6 http://www.example/ > /dev/null
  do_traceroute 4 192.0.2.1 > /dev/null
  assert_eq "-I wlan0 -i 0.2 -c 10 192.0.2.1" "$(cat "$T/calls.ping")" "ping"
  assert_eq "-I wlan0 -i 0.2 -c 10 2001:db8::1" "$(cat "$T/calls.ping6")" "ping6"
  assert_contains "$(cat "$T/calls.curl")" "-6 --interface wlan0 " "curl"
  assert_contains "$(cat "$T/calls.traceroute")" "-i wlan0 " "traceroute"
}

test_dig_and_nc_use_the_address_of_the_interface() {
  setup_bind
  BIND_DEVNAME=yes
  do_dnslookup 192.0.2.53 A www.example > /dev/null
  do_dnslookup 2001:db8::53 AAAA www.example > /dev/null
  do_portscan 4 www.example 443 > /dev/null
  assert_eq "-b 192.0.2.5 @192.0.2.53 www.example A +time=1
-b 2001:db8::5 @2001:db8::53 www.example AAAA +time=1" "$(cat "$T/calls.dig")" "dig"
  assert_eq "-zv4 -s 192.0.2.5 -w1 www.example 443" "$(cat "$T/calls.nc")" "nc"
}

test_nameservers_come_from_the_file() {
  linux_only
  load_funcs funcb func2
  printf 'nameserver 192.0.2.53\nnameserver 2001:db8::53\nnameserver 198.51.100.53\n' > "$T/resolv"
  NAMESERVERS_FILE="$T/resolv"
  assert_eq "192.0.2.53,198.51.100.53" "$(get_v4nameservers)" "IPv4"
  assert_eq "2001:db8::53" "$(get_v6nameservers)" "IPv6"
}

test_lease_file_makes_the_configuration_dhcp() {
  linux_only
  load_funcs funcb func2
  printf "ip_address='192.0.2.5'\nsubnet_mask='255.255.255.0'\nrouters='192.0.2.1'\n" > "$T/lease"
  DHCP4_LEASE_FILE="$T/lease"
  assert_eq "dhcp" "$(get_v4ifconf wlan0 Wi-Fi)" "v4ifconf"
  assert_eq "192.0.2.5" "$(get_dhcp4_data wlan0 | get_dhcp4_addr)" "DHCP address"
}

test_no_lease_file_is_dhcp_without_a_lease() {
  linux_only
  load_funcs funcb func2
  DHCP4_LEASE_FILE="$T/no-such-lease"
  assert_eq "dhcp" "$(get_v4ifconf wlan0 Wi-Fi)" "v4ifconf"
  assert_eq "" "$(get_dhcp4_data wlan0)" "lease data"
  make_shim ip 'exit 0'
  check_v4autoconf wlan0 dhcp > /dev/null
  assert_eq 1 $? "autoconf without an address and a lease"
}

run_tests
