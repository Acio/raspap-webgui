#!/bin/bash
#
# The config file helper (raspap-config-file.sh) is the root boundary for the
# hostapd, dhcpcd and dnsmasq files that the web interface changes. These tests
# check that its option filters can not be bypassed to make a service run a
# program or read or write a file as root.

. /s/tests/fork/lib.sh

install -o root -g root -m 755 "$S/installers/config-file.sh" /usr/local/sbin/raspap-config-file.sh
mkdir -p /etc/dnsmasq.d /etc/hostapd
cf() { /usr/local/sbin/raspap-config-file.sh "$@"; }

echo "== dnsmasq: a long line is not split into a hidden directive"
# dnsmasq splits a line longer than its 1024-byte read buffer, so the tail of a
# long comment becomes a directive (for example dhcp-script, which runs as root)
rm -f /etc/dnsmasq.d/090_split.conf
python3 -c 'import sys; sys.stdout.write("#"+"A"*1023+"dhcp-script=/tmp/x.sh\n")' > /tmp/d
printf 'interface=wlan0\ndhcp-range=10.3.141.50,10.3.141.254,255.255.255.0,12h\n' >> /tmp/d
cf install dnsmasq split < /tmp/d > /dev/null 2>&1; rc=$?
c "the long comment line is refused" '[ "$rc" != 0 ] && [ ! -e /etc/dnsmasq.d/090_split.conf ]'
# a normal dnsmasq file still installs
printf 'interface=wlan0\ndhcp-range=10.3.141.50,10.3.141.254,255.255.255.0,12h\nport=0\n' > /tmp/ok
cf install dnsmasq ok > /dev/null 2>&1
c "a normal dnsmasq file still installs" '[ -f /etc/dnsmasq.d/090_ok.conf ]'

finish
