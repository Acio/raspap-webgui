#!/bin/bash
#
# The VPN file helper (raspap-vpn-file.sh) is the root boundary for the OpenVPN
# client configuration, which OpenVPN runs as root. These tests check that the
# option filter can not be bypassed with an OpenVPN inline block (<ca> ...
# </ca>), where the text after the close tag stays a directive.

. /s/tests/fork/lib.sh

install -o root -g root -m 755 "$S/installers/vpn-file.sh" /usr/local/sbin/raspap-vpn-file.sh
mkdir -p /etc/openvpn/client
vf() { /usr/local/sbin/raspap-vpn-file.sh "$@"; }
active() { basename "$(readlink -f /etc/openvpn/client/client.conf 2>/dev/null)" 2>/dev/null; }

echo "== OpenVPN: a directive hidden after an inline close tag is refused"
rm -f /etc/openvpn/client/*.conf
printf 'client\ndev tun\nremote vpn.example.com 1194\n<ca>\nMIIBdata\n</ca> plugin /tmp/evil.so\n' > /tmp/o
vf openvpn install hidden client < /tmp/o > /dev/null 2>&1; rc=$?
c "the smuggled plugin is refused, no config installed" '[ "$rc" != 0 ] && [ ! -e /etc/openvpn/client/hidden_client.conf ]'

printf 'client\ndev tun\n<ca>\nMIIBdata\n</ca> up /tmp/evil.sh\n' > /tmp/o
vf openvpn install hidden2 client < /tmp/o > /dev/null 2>&1
c "a smuggled up script is refused" '[ ! -e /etc/openvpn/client/hidden2_client.conf ]'

# plain denied options are still refused
printf 'client\ndev tun\nplugin /tmp/evil.so\n' > /tmp/o
vf openvpn install plain client < /tmp/o > /dev/null 2>&1
c "a plain plugin line is still refused" '[ ! -e /etc/openvpn/client/plain_client.conf ]'

echo "== OpenVPN: a normal config with inline blocks still installs"
cat > /tmp/o <<'OVPN'
client
dev tun
proto udp
remote vpn.example.com 1194
cipher AES-256-GCM
# an inline comment
<ca>
MIIBogIBADANBgkqhkiG9w0BAQEFAASCA:/+data+/base64==
MIIBogIBADANBgkqhkiG9w0BAQEFAASCA
</ca>
<tls-crypt>
-----BEGIN OpenVPN Static key V1-----
abcdef0123456789
-----END OpenVPN Static key V1-----
</tls-crypt>
<connection>
remote vpn2.example.com 1195
</connection>
OVPN
vf openvpn install good client < /tmp/o > /dev/null 2>&1; rc=$?
c "a normal config with inline ca, tls-crypt and connection installs" '[ "$rc" = 0 ] && [ -f /etc/openvpn/client/good_client.conf ]'

finish
