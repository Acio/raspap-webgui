#!/bin/bash
#
# RaspAP config file helper
#
# Description: Installs the configuration files of the hotspot services that
# the web interface changes. www-data runs this script with sudo. The new
# content comes on stdin, so there is no temporary file in /tmp. Each kind of
# file has a fixed target, and the script refuses the options that make a
# service run a program, include another file, or write a file as root.
#   install hostapd [<interface>]   /etc/hostapd/hostapd.conf (hostapd-<interface>.conf)
#   install dhcpcd                  /etc/dhcpcd.conf
#   install dnsmasq <name>          /etc/dnsmasq.d/090_<name>.conf
#   install adblock-custom          /etc/raspap/adblock/custom.txt
#   remove dnsmasq <name>           /etc/dnsmasq.d/090_<name>.conf
# Installed as /usr/local/sbin/raspap-config-file.sh.
# License: GNU General Public License v3.0
#
# You are not obligated to bundle the LICENSE file with your RaspAP projects as long
# as you leave these references intact in the header comments of your source files.

set -o nounset
set -o pipefail

readonly max_size=1048576
readonly adblock_dir="/etc/raspap/adblock/"

die() {
    echo "raspap-config-file: $2" >&2
    exit "$1"
}

usage() {
    die 2 "usage: $0 install hostapd [<interface>] | dhcpcd | dnsmasq <name> | adblock-custom, or remove dnsmasq <name>"
}

# An interface name, or a name of a RaspAP dnsmasq file (raspap, adblock)
valid_name() {
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,14}$ ]] && [[ "$1" != *..* ]]
}

# The options of each kind that the file must not have. A line is
# "option=value", "option value" or "option", with spaces before it.
check_hostapd() {
    awk '
        /^[[:space:]]*(#|$)/ { next }
        {
            line = $0; sub(/^[[:space:]]+/, "", line)
            key = line; sub(/[[:space:]]*=.*/, "", key)
            value = line; sub(/^[^=]*=/, "", value)
            if (key == "dump_file") { print key; exit 1 }
            if (key == "ctrl_interface" && value != "/var/run/hostapd" && value !~ /^DIR=\/var\/run\/hostapd( |$)/) { print key; exit 1 }
            # an option that names a file (accept_mac_file, wpa_psk_file, ca_cert,
            # private_key ...) makes hostapd read or write that file as root. Only
            # the free-text fields and ctrl_interface may hold a path.
            if (key != "ctrl_interface" && key != "ssid" && key != "ssid2" && key != "wpa_passphrase" && value ~ /\//) { print key; exit 1 }
        }' "$1"
}

check_dhcpcd() {
    awk '
        /^[[:space:]]*(#|$)/ { next }
        {
            line = $0; sub(/^[[:space:]]+/, "", line)
            key = line; sub(/[[:space:]].*/, "", key)
            if (key == "script" || key == "env" || key == "logfile") { print key; exit 1 }
        }' "$1"
}

check_dnsmasq() {
    # an allowlist of the options that the web interface writes. Each other
    # option is refused, also an option with spaces around "=".
    awk -v adblock="$adblock_dir" '
        /^[[:space:]]*(#|$)/ { next }
        {
            line = $0
            sub(/[[:space:]]+#.*$/, "", line)
            sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line)
            if (line !~ /^[a-z-]+(=[^[:space:]]*)?$/) { print line; exit 1 }
            key = line; sub(/=.*/, "", key)
            value = line; if (index(line, "=")) { sub(/^[^=]*=/, "", value) } else { value = "" }
            if (key ~ /^(interface|bind-dynamic|bind-interfaces|server|no-resolv|domain-needed|bogus-priv|dhcp-range|dhcp-option|dhcp-host|dhcp-ignore|log-dhcp|log-queries)$/) { next }
            if (key == "port" && value == "0") { next }
            if (key == "conf-dir" && value == "/etc/dnsmasq.d") { next }
            if (key == "conf-file" && value == adblock "domains.txt") { next }
            if (key == "addn-hosts" && (value == adblock "hostnames.txt" || value == adblock "custom.txt")) { next }
            if (key == "log-facility" && (value == "/var/log/dnsmasq.log" || value ~ /^[A-Za-z0-9]+$/)) { next }
            print key; exit 1
        }' "$1"
}

# The custom blocklist is an addn-hosts file: "<IP address> <name> ..." lines
# and comments only
check_hosts() {
    awk '
        /^[[:space:]]*(#|$)/ { next }
        {
            line = $0; sub(/[[:space:]]*#.*$/, "", line)
            if (line !~ /^[[:space:]]*[0-9A-Fa-f.:]+[[:space:]]+[A-Za-z0-9_.-]+([[:space:]]+[A-Za-z0-9_.-]+)*[[:space:]]*$/) { print $1; exit 1 }
        }' "$1"
}

# Writes stdin to the target. The temporary file is in the same directory and
# starts with ".", so dnsmasq does not read it. The new file gets the owner and
# the mode of the old file.
install_file() {
    local target="$1" kind="$2" dir base tmp option
    dir="$(dirname "$target")"
    base="$(basename "$target")"
    [ -d "$dir" ] || die 1 "no directory $dir"
    tmp="$(mktemp "$dir/.$base.XXXXXX")" || die 1 "mktemp failed"
    trap 'rm -f "$tmp"' EXIT
    head -c $((max_size + 1)) > "$tmp" || die 1 "can not write $tmp"
    [ "$(stat -c %s "$tmp")" -le "$max_size" ] || die 2 "the file is too large"
    [ "$(tr -d '\000' < "$tmp" | wc -c)" = "$(stat -c %s "$tmp")" ] || die 2 "the file has a NUL byte"
    # A service with a fixed read buffer splits a line that is longer than the
    # buffer into two lines, so the second part becomes a directive that the
    # checks below did not see (dnsmasq splits at 1024 bytes). Refuse long lines.
    LC_ALL=C awk 'length > 1024 { exit 1 }' "$tmp" || die 2 "a line is too long"
    case "$kind" in
        hostapd|dhcpcd|dnsmasq)
            if ! option="$(check_"$kind" "$tmp")"; then
                die 2 "option not allowed in the $kind configuration: $option"
            fi
            ;;
        adblock-custom)
            if ! option="$(check_hosts "$tmp")"; then
                die 2 "invalid line in the custom blocklist: $option"
            fi
            ;;
    esac
    if [ "$kind" = hostapd ]; then
        # the WiFi password: root and the web interface (group www-data) only
        chown root:www-data "$tmp" && chmod 640 "$tmp" || die 1 "can not set the mode of $tmp"
    elif [ -e "$target" ]; then
        chown --reference="$target" "$tmp" && chmod --reference="$target" "$tmp" || die 1 "can not set the mode of $tmp"
    else
        chown root:root "$tmp" && chmod 644 "$tmp" || die 1 "can not set the mode of $tmp"
    fi
    mv -f "$tmp" "$target" || die 1 "can not write $target"
    trap - EXIT
}

[ "$(id -u)" = 0 ] || die 1 "must run as root"
[ "$#" -ge 2 ] || usage

case "$1 $2" in
    "install hostapd")
        if [ "$#" -eq 2 ]; then
            install_file /etc/hostapd/hostapd.conf hostapd
        elif [ "$#" -eq 3 ] && valid_name "$3"; then
            install_file "/etc/hostapd/hostapd-$3.conf" hostapd
        else
            usage
        fi
        ;;
    "install dhcpcd")
        [ "$#" -eq 2 ] || usage
        install_file /etc/dhcpcd.conf dhcpcd
        ;;
    "install dnsmasq")
        [ "$#" -eq 3 ] && valid_name "$3" || usage
        install_file "/etc/dnsmasq.d/090_$3.conf" dnsmasq
        ;;
    "install adblock-custom")
        [ "$#" -eq 2 ] || usage
        install_file "${adblock_dir}custom.txt" adblock-custom
        ;;
    "remove dnsmasq")
        [ "$#" -eq 3 ] && valid_name "$3" || usage
        [ -f "/etc/dnsmasq.d/090_$3.conf" ] || die 1 "no file /etc/dnsmasq.d/090_$3.conf"
        rm -f "/etc/dnsmasq.d/090_$3.conf"
        ;;
    *)
        usage
        ;;
esac
