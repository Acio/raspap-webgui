#!/bin/bash
#
# The VPN file helper (raspap-vpn-file.sh) is the root boundary for the OpenVPN
# client configuration, which OpenVPN runs as root. These tests check that the
# option filter can not be bypassed with an OpenVPN inline block (<ca> ...
# </ca>). OpenVPN ends a block only at a line that starts with the close tag, so
# a line with text before the tag ("x</ca>") stays block content. The filter
# must end a block at the same place, or a later block hides a directive such as
# plugin, which OpenVPN runs as root.

. /s/tests/fork/lib.sh

install -o root -g root -m 755 "$S/installers/vpn-file.sh" /usr/local/sbin/raspap-vpn-file.sh
mkdir -p /etc/openvpn/client
vf() { /usr/local/sbin/raspap-vpn-file.sh "$@"; }

echo "== OpenVPN: an inline block does not hide a directive"

# The reported bypass: "x</ca>" is block content for OpenVPN, but the old filter
# ended the block there; the next <cert> then hid the plugin line.
rm -f /etc/openvpn/client/*.conf
printf 'client\ndev tun\n<ca>\nx</ca>\n<cert>\nDATA\n</ca>\nplugin /tmp/evil.so\n<cert>\nDATA\n</cert>\n<key>\nDATA\n</key>\n' > /tmp/o
vf openvpn install hide1 client < /tmp/o > /dev/null 2>&1; rc=$?
c "a plugin hidden by a reopened block is refused" '[ "$rc" != 0 ] && [ ! -e /etc/openvpn/client/hide1_client.conf ]'

# the same shape with <key> as the hiding block
printf 'client\ndev tun\n<ca>\nx</ca>\n<key>\nDATA\n</ca>\nplugin /tmp/evil.so\n<key>\nDATA\n</key>\n' > /tmp/o
vf openvpn install hide2 client < /tmp/o > /dev/null 2>&1
c "a plugin hidden by a reopened key block is refused" '[ ! -e /etc/openvpn/client/hide2_client.conf ]'

# reopen the same tag name
printf 'client\ndev tun\n<ca>\nx</ca>\n<ca>\nDATA\n</ca>\nplugin /tmp/evil.so\n' > /tmp/o
vf openvpn install hide3 client < /tmp/o > /dev/null 2>&1
c "a plugin hidden by a reopened ca block is refused" '[ ! -e /etc/openvpn/client/hide3_client.conf ]'

# text after the close tag on the same line (OpenVPN ignores it; refuse anyway)
printf 'client\ndev tun\n<ca>\nDATA\n</ca> plugin /tmp/evil.so\n' > /tmp/o
vf openvpn install hide4 client < /tmp/o > /dev/null 2>&1
c "a close tag with text after it is refused" '[ ! -e /etc/openvpn/client/hide4_client.conf ]'

# a nested block inside <connection> must not hide the </connection>
printf 'client\ndev tun\n<connection>\n<ca>\nx</connection>\nplugin /tmp/evil.so\nDATA\n</ca>\n</connection>\n' > /tmp/o
vf openvpn install hide5 client < /tmp/o > /dev/null 2>&1
c "a nested tag in a connection block is refused" '[ ! -e /etc/openvpn/client/hide5_client.conf ]'

# a plain denied option is still refused
printf 'client\ndev tun\nplugin /tmp/evil.so\n' > /tmp/o
vf openvpn install plain client < /tmp/o > /dev/null 2>&1
c "a plain plugin line is still refused" '[ ! -e /etc/openvpn/client/plain_client.conf ]'

printf 'client\ndev tun\ntls-crypt-v2-verify /tmp/evil.sh\n' > /tmp/o
vf openvpn install v2 client < /tmp/o > /dev/null 2>&1
c "tls-crypt-v2-verify is refused" '[ ! -e /etc/openvpn/client/v2_client.conf ]'
printf 'client\ndev tun\n<ca>\nDATA\n' > /tmp/o
vf openvpn install noend client < /tmp/o > /dev/null 2>&1
c "a block without an end is refused" '[ ! -e /etc/openvpn/client/noend_client.conf ]'

echo "== OpenVPN: two independent checks"
eval "$(sed -n '/^check_openvpn()/,/^}/p; /^check_openvpn_blocks()/,/^}/p' "$S/installers/vpn-file.sh")"
printf '<ca>\nDATA\nplugin /tmp/evil.so\n</ca>\n' > /tmp/in
printf '<ca>\nx</ca>\n<cert>\nDATA\n</ca>\nplugin /tmp/evil.so\n<cert>\nDATA\n</cert>\n' > /tmp/re
c "the option check alone finds plugin in a block and in a reopened block" '[ "$(check_openvpn /tmp/in)" = plugin ] && [ "$(check_openvpn /tmp/re)" = plugin ]'
c "the block check alone refuses a reopened block" '! check_openvpn_blocks /tmp/re > /dev/null'
c "the block check alone accepts a denied option (it only knows blocks)" 'check_openvpn_blocks /tmp/in > /dev/null'

echo "== OpenVPN: a normal config with inline blocks still installs"
cat > /tmp/o <<'OVPN'
client
dev tun
proto udp
remote vpn.example.com 1194
cipher AES-256-GCM
# an inline comment, <not a tag>
<ca>
MIIBogIBADANBgkqhkiG9w0BAQEFAASCA:/+data+/base64==
MIIBogIBADANBgkqhkiG9w0BAQEFAASCA
</ca>
<cert>
MIIBogIBADANBgkqhkiG9w0BAQEFAASCA
</cert>
<key>
MIIBogIBADANBgkqhkiG9w0BAQEFAASCA
</key>
<tls-crypt>
-----BEGIN OpenVPN Static key V1-----
abcdef0123456789
-----END OpenVPN Static key V1-----
</tls-crypt>
<connection>
remote vpn2.example.com 1195 udp
</connection>
auth-user-pass login.conf
OVPN
vf openvpn install good client < /tmp/o > /dev/null 2>&1; rc=$?
c "a normal config with ca, cert, key, tls-crypt and connection installs" '[ "$rc" = 0 ] && [ -f /etc/openvpn/client/good_client.conf ]'

finish
