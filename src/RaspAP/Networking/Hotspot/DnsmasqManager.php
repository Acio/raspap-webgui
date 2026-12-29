<?php

/**
 * A dnsmasq configuration manager for RaspAP
 *
 * @description Class methods to get, build and save dnsmasq configs 
 * @author      Bill Zimmerman <billzimmerman@gmail.com>
 * @license     https://github.com/raspap/raspap-webgui/blob/master/LICENSE
 */

declare(strict_types=1);

namespace RaspAP\Networking\Hotspot;

use RaspAP\Messages\StatusMessage;

class DnsmasqManager
{
    private const CONF_DEFAULT = '/etc/dnsmasq.d/';
    private const CONF_SUFFIX = '.conf';
    private const CONF_RASPAP = '090_raspap';

    /**
     * Retrieves dnsmasq configuration for an interface
     *
     * @param string $iface
     * @return array
     * @throws \RuntimeException
     */
    public function getConfig(string $iface): array
    {
        $configFile = RASPI_DNSMASQ_PREFIX . "$iface.conf";
        $lines = [];

        if (!file_exists($configFile)) {
            throw new \RuntimeException("dnsmasq config not found:  $configFile");
        }
        if (!is_readable($configFile)) {
            throw new \RuntimeException("Unable to read dnsmasq config: $configFile");
        }
        if (!function_exists('ParseConfig')) {
            throw new \RuntimeException("Unable to execute ParseConfig()");
        }

        exec('cat ' . escapeshellarg($configFile), $lines, $status);
        if ($status !== 0 || empty($lines)) {
            throw new \RuntimeException("Failed to read dnsmasq config for $iface");
        }

        $config = ParseConfig($lines);
        return $config;
    }

    /**
     * Builds a dnsmasq configuration
     * @param array   $syscfg
     * @param string  $iface
     * @param bool    $wifiAPEnable
     * @param bool    $bridgedEnable
     * @return array  $config
     * @throws \RuntimeException
     */
    public function buildConfig(?array $syscfg, string $iface, bool $wifiAPEnable, bool $bridgedEnable): array
    {
        // fallback: if no syscfg for interface seed with defaults
        if ($syscfg === null) {
            $syscfg = [];
            $dhcp_range = getDefaultNetValue('dnsmasq', $iface, 'dhcp-range');
            if ($dhcp_range !== false) {
                $syscfg['dhcp-range'] = $dhcp_range;
            }
        }

        if ($wifiAPEnable == 1) {
            // Enable uap0 configuration for ap-sta mode
            // Set dhcp-range from system config, fallback to default if undefined
            $dhcp_range = ($syscfg['dhcp-range'] == '') ? getDefaultNetValue('dnsmasq','uap0','dhcp-range') : $syscfg['dhcp-range'];
            $config = [ '# RaspAP uap0 configuration' ];
            $config[] = 'interface=lo,uap0               # Enable uap0 interface for wireless client AP mode';
            $config[] = 'bind-dynamic                    # Hybrid between --bind-interfaces and default';
            $config[] = 'server=8.8.8.8                  # Forward DNS requests to Google DNS';
            $config[] = 'domain-needed                   # Don\'t forward short names';
            $config[] = 'bogus-priv                      # Never forward addresses in the non-routed address spaces';
            $config[] = 'dhcp-range='.$dhcp_range;
            if (!empty($syscfg['dhcp-option'])) {
                $config[] = 'dhcp-option='.$syscfg['dhcp-option'];
            }
            $config[] = PHP_EOL;
            $this->scanConfigDir(SELF::CONF_DEFAULT,'uap0',$status);
        } elseif ($bridgedEnable !==1) {
            $dhcp_range = (($syscfg['dhcp-range'] ?? '') == '') ? getDefaultNetValue('dnsmasq',$iface,'dhcp-range') : $syscfg['dhcp-range'];
            $config = [ '# RaspAP '.$_POST['interface'].' configuration' ];
            $config[] = 'interface='.$_POST['interface'];
            $config[] = 'domain-needed';
            // no default range for some interfaces (e.g. wlx*): an empty dhcp-range stops dnsmasq from starting
            if (!empty($dhcp_range)) {
                $config[] = 'dhcp-range='.$dhcp_range;
            }

            // handle multiple dhcp-host + option entries
            if (!empty($syscfg['dhcp-host'])) {
                if (is_array($syscfg['dhcp-host'])) {
                    foreach ($syscfg['dhcp-host'] as $host) {
                        $config[] = 'dhcp-host=' . $host;
                    }
                } else {
                    $config[] = 'dhcp-host=' . $syscfg['dhcp-host'];
                }
            }
            if (!empty($syscfg['dhcp-option'])) {
                $dhcpOptions = (array) $syscfg['dhcp-option'];
                $grouped = [];

                foreach ($dhcpOptions as $opt) {
                    $parts = explode(',', $opt, 2);
                    if (count($parts) < 2) {
                        continue; // skip malformed option
                    }
                    list($code, $value) = $parts;
                    $grouped[$code][] = $value;
                }
                foreach ($grouped as $code => $values) {
                    $config[] = 'dhcp-option=' . $code . ',' . implode(',', $values);
                }
            }
            $config[] = PHP_EOL;
        }
        return $config;
    }

    /**
     * Builds an extended dnsmasq configuration
     *
     * @param string $iface
     * @param array $post_data
     * @return array $config
     */
    public function buildConfigEx(string $iface, array $post_data): array
    {
        $config[] = '# RaspAP '. $iface .' configuration';
        $config[] = 'interface='. $iface;
        $leaseTime = ($post_data['RangeLeaseTimeUnits'] !== 'i')
            ? $post_data['RangeLeaseTime'] . $post_data['RangeLeaseTimeUnits']
            : 'infinite';
        $config[] = 'dhcp-range=' . $post_data['RangeStart'] . ',' .
            $post_data['RangeEnd'] . ',' .
            $post_data['SubnetMask'] . ',' .
            $leaseTime;
        //  Static leases
        $staticLeases = array();
        if (isset($post_data["static_leases"]["mac"])) {
            for ($i=0; $i < count($post_data["static_leases"]["mac"]); $i++) {
                $mac = trim($post_data["static_leases"]["mac"][$i]);
                $ip  = trim($post_data["static_leases"]["ip"][$i]);
                $comment  = trim($post_data["static_leases"]["comment"][$i]);
                if ($mac != "" && $ip != "") {
                    $staticLeases[] = array('mac' => $mac, 'ip' => $ip, 'comment' => $comment);
                }
            }
        }
        //  Sort ascending by IPs
        usort($staticLeases, [$this, 'compareIPs']);
        //  Update config
        for ($i = 0; $i < count($staticLeases); $i++) {
            $mac = $staticLeases[$i]['mac'];
            $ip = $staticLeases[$i]['ip'];
            $comment = $staticLeases[$i]['comment'];
            $config[] = "dhcp-host=$mac,$ip # $comment";
        }
        if ($post_data['no-resolv'] == "1") {
            $config[] = "no-resolv";
        }
        foreach (($post_data['server'] ?? []) as $server) {
            $config[] = "server=$server";
        }
        // with the DNS server disabled, DNS1 falls back to the interface's own address
        $dns1 = $post_data['DNS1'] ?? '';
        if (empty($dns1) && ($post_data['disable-dns'] ?? '') == "1") {
            $dns1 = $post_data['StaticIP'] ?? '';
        }
        if (!empty($dns1)) {
            $dnsOption = "dhcp-option=6," . $dns1;
            if (!empty($post_data['DNS2'])) {
                $dnsOption .= ',' . $post_data['DNS2'];
            }
            $config[] = $dnsOption;
        }
        if ($post_data['dhcp-ignore'] == "1") {
            $config[] = 'dhcp-ignore=tag:!known';
        }
        $config[]= PHP_EOL;
        return $config;
    }

    /**
     * Builds a RaspAP default dnsmasq config
     * Written to 090_raspap.conf
     *
     * @param array $post_data
     * @return array $config
     */
    public function buildDefault(array $post_data): array
    {
        // preamble
        $config[] = '# RaspAP default config';
        $config[] = 'log-facility='. RASPI_DHCPCD_LOG;
        $config[] = 'conf-dir=/etc/dnsmasq.d';

        // port=0 turns off the DNS server, so another one (e.g. Pi-hole) can use port 53
        if (($post_data['disable-dns'] ?? '') == "1") {
            $config[] = 'port=0';
        }

        // handle log option
        if (($post_data['log-dhcp'] ?? '') == "1") {
            $config[] = "log-dhcp";
        }
        if (($post_data['log-queries'] ?? '') == "1") {
            // "extra" prefixes each logged query with the requesting client's IP address
            $config[] = ($post_data['log-queries-extra'] ?? '') == "1" ? "log-queries=extra" : "log-queries";
        }
        $config[] = PHP_EOL;

        return $config; 
    }

    /**
     * Saves dnsmasq configuration for an interface
     *
     * @param array $config
     * @param string $iface
     * @return bool
     */
    public function saveConfig(array $config, string $iface): bool
    {
        $configFile = RASPI_DNSMASQ_PREFIX . $iface . SELF::CONF_SUFFIX;

        $config = join(PHP_EOL, $config);
        if (!\RaspAP\System\ConfigFile::install('dnsmasq', $iface, $config)) {
            throw new \RuntimeException("Failed to copy temp config to $configFile");
            return false;
        }

        $this->applyChanges(false);

        return true;
    }

    /**
     * Saves dnsmasq default configuration
     *
     * @param array $config
     * @return bool
     */
    public function saveConfigDefault(array $config): bool
    {
        $configFile = SELF::CONF_DEFAULT . SELF::CONF_RASPAP . SELF::CONF_SUFFIX;

        // dnsmasq only reads its port at startup, so a change needs a restart
        $portChanged = $this->isDnsDisabled($configFile) !== in_array('port=0', $config);

        $config = join(PHP_EOL, $config);
        // the helper adds the prefix 090_ itself
        if (!\RaspAP\System\ConfigFile::install('dnsmasq', 'raspap', $config)) {
            throw new \RuntimeException("Failed to copy temp config to $configFile");
            return false;
        }

        $this->applyChanges($portChanged);

        return true;
    }

    /**
     * Applies saved changes to the dnsmasq service
     *
     * Reloads the service, or restarts it when forced or when it is not
     * running, as systemd refuses to reload an inactive unit.
     *
     * @param bool $forceRestart
     * @throws \RuntimeException
     */
    private function applyChanges(bool $forceRestart): void
    {
        exec('systemctl is-active --quiet dnsmasq.service', $output, $status);
        $action = ($forceRestart || $status !== 0) ? 'restart' : 'reload';
        exec('sudo systemctl ' . $action . ' dnsmasq.service', $output, $status);
        if ($status !== 0) {
            throw new \RuntimeException("Failed to $action dnsmasq service");
        }
    }

    /**
     * Checks whether a dnsmasq config file disables the DNS server (port=0)
     *
     * @param string $configFile
     * @return bool
     */
    private function isDnsDisabled(string $configFile): bool
    {
        $contents = @file_get_contents($configFile);
        return $contents !== false && preg_match('/^\s*port\s*=\s*0\s*$/m', $contents) === 1;
    }

    /**
     * Validates dnsmasq user input from $_POST object
     *
     * @param array $post_data
     * @return array $errors
     */
    public function validate(array $post_data): array
    {
        $errors = [];
        $encounteredIPs = [];

        // with port=0, dnsmasq no longer gives DHCP clients its own address as their DNS server.
        // DNS1 falls back to the interface's static IP, so one of them must be set
        if (($post_data['disable-dns'] ?? '') == "1" && empty($post_data['DNS1']) && empty($post_data['StaticIP'])) {
            $errors[] = _('A DNS server for the DHCP clients is required when the dnsmasq DNS server is disabled');
        }

        if (isset($post_data["static_leases"]["mac"])) {
            $leases = $post_data["static_leases"];
            if (!is_array($leases["mac"]) || !is_array($leases["ip"] ?? null)) {
                return [_('Invalid static leases')];
            }
            for ($i=0; $i < count($leases["mac"]); $i++) {
                $mac = trim((string)$leases["mac"][$i]);
                $ip  = trim((string)($leases["ip"][$i] ?? ''));
                $comment = (string)($leases["comment"][$i] ?? '');
                // hardened fork: validateMac() ignores other characters, but
                // the value goes into the configuration as it is
                if (!validateMac($mac) || !preg_match('/^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$/D', $mac)) {
                    $errors[] = sprintf(_('Invalid MAC address: %s'), $mac);
                }
                // hardened fork: the values go into the dnsmasq configuration
                if (!filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4)) {
                    $errors[] = sprintf(_('Invalid IP address: %s'), $ip);
                }
                if (!self::validComment($comment)) {
                    $errors[] = _('Invalid comment: use at most 64 characters, without control characters');
                }
                if (in_array($ip, $encounteredIPs, true)) {
                    $errors[] = sprintf(_('Duplicate IP address entered: %s'), $ip);
                } else {
                    $encounteredIPs[] = $ip;
                }
            }
        }
        // hardened fork: the upstream DNS servers and the DNS options go into
        // the dnsmasq configuration, and the DHCP page shows them again
        $servers = $post_data['server'] ?? [];
        if (!is_array($servers)) {
            $errors[] = _('Invalid upstream DNS server');
        } else {
            foreach ($servers as $server) {
                if (!self::validUpstreamServer((string)$server)) {
                    $errors[] = sprintf(_('Invalid upstream DNS server: %s'), (string)$server);
                }
            }
        }
        foreach (['DNS1', 'DNS2'] as $key) {
            $dns = $post_data[$key] ?? '';
            if ($dns !== '' && !filter_var((string)$dns, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4)) {
                $errors[] = sprintf(_('Invalid DNS server: %s'), (string)$dns);
            }
        }
        return $errors;
    }

    /**
     * Hardened fork: an upstream server of dnsmasq: an IP address with an
     * optional #port, or /domain/[/domain/...] with an optional address
     *
     * @param string $server
     * @return bool
     */
    public static function validUpstreamServer(string $server): bool
    {
        $addr = function (string $a): bool {
            if (preg_match('/^(.+)#([0-9]{1,5})$/D', $a, $m)) {
                $a = $m[1];
                if ((int)$m[2] < 1 || (int)$m[2] > 65535) {
                    return false;
                }
            }
            return filter_var($a, FILTER_VALIDATE_IP) !== false;
        };
        if (preg_match('#^((?:/[A-Za-z0-9_.-]{1,253})+)/(.*)$#D', $server, $m)) {
            return $m[2] === '' || $m[2] === '#' || $addr($m[2]);
        }
        return $addr($server);
    }

    /**
     * Hardened fork: a static lease comment: at most 64 characters, without
     * control characters (a new line would add a configuration line)
     *
     * @param string $comment
     * @return bool
     */
    public static function validComment(string $comment): bool
    {
        return preg_match('/^[^\x00-\x1F\x7F]{0,64}$/Du', $comment) === 1;
    }

    /**
     * Removes a configuration block for the specified interface
     *
     * @param string $iface
     * @param StatusMessage $status
     * @return bool $result
     */
    public function remove(string $iface, StatusMessage $status): bool
    {
        if (\RaspAP\System\ConfigFile::remove('dnsmasq', $iface)) {
            $status->addMessage('Dnsmasq configuration for '.$iface.' removed.', 'success');
            return true;
        } else {
            $status->addMessage('Failed to remove dnsmasq configuration for '.$iface.'.', 'danger');
            return false;
        }
    }

    /**
     * Scans configuration dir for the specified interface
     * Non-matching configs are removed, optional adblock.conf is protected
     *
     * @param string $dir_conf
     * @param string $interface
     * @return bool
     */
    public function scanConfigDir(string $dir_conf, string $interface): bool
    {
        $syscnf = preg_grep('~\.(conf)$~', scandir($dir_conf));
        foreach ($syscnf as $cnf) {
            if ($cnf !== '090_adblock.conf' && !preg_match('/.*_'.$interface.'.conf/', $cnf)) {
                // only the files of RaspAP (090_<name>.conf) can be removed
                if (preg_match('/^090_(.+)\.conf$/', $cnf, $m)) {
                    \RaspAP\System\ConfigFile::remove('dnsmasq', $m[1]);
                }
                return true;
            }
        }
    }

    /**
     * Compares two IPs
     *
     * @param array $ip1
     * @param array $ip2
     * @return int
     */
    private function compareIPs(array $ip1, array $ip2): int
    {
        $ipu1 = sprintf('%u', ip2long($ip1["ip"])) + 0;
        $ipu2 = sprintf('%u', ip2long($ip2["ip"])) + 0;
        return $ipu1 <=> $ipu2;
    }

    /**
     * Add static DHCP lease
     *
     * @param string $iface
     * @param string $mac
     * @param string $ip
     * @param string|null $comment
     * @return bool
     */
    public function addStaticLease(string $iface, string $mac, string $ip, ?string $comment = null): bool
    {
        return false;
    }
}

