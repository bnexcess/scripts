## Cloudflare - Update CF IP ranges for Haproxy Enforce 

## This is generate a list of ips for the enforce cloudflare setup in haproxy

Add a Cronjob to use:
	
	 0 3 * * * bash /path/to/script/cf-haproxy-ip-update.sh >> /var/log/update-cloudflare-ips.log 2>&1

Sample Log:

    # bash /path/to/script/cf-haproxy-ip-update.sh
    [2026-12-16 00:21:46] ==================================================
    [2026-12-16 00:21:46] Starting Cloudflare IP list update
    [2026-12-16 00:21:46] ==================================================
    [2026-12-16 00:21:46] Downloading Cloudflare IPv4 ranges...
    [2026-12-16 00:21:47] Downloading Cloudflare IPv6 ranges...
    [2026-12-16 00:21:47] Validating downloaded IP ranges...
    Validated IPv4 ranges: 15
    Validated IPv6 ranges: 7
    [2026-12-16 00:21:47] Successfully validated 22 Cloudflare IP ranges.
    [2026-12-16 00:21:47] New Cloudflare IP ranges detected:
    [2026-12-16 00:21:47]   ADDED: 103.21.244.0/22
    [2026-12-16 00:21:47]   ADDED: 103.22.200.0/22
    [2026-12-16 00:21:47] Previous list backed up to /etc/haproxy/lists/cloudflare-ips.txt.bak
    [2026-12-16 00:21:47] Installing updated Cloudflare IP list...
    [2026-12-16 00:21:47] Testing HAProxy configuration...
    [2026-12-16 00:21:47] Command: haproxy -c -f /etc/haproxy/conf -f /etc/haproxy/conf.d
    [2026-12-16 00:21:47] Configuration file is valid
    [2026-12-16 00:21:47] HAProxy configuration is valid.
    [2026-12-16 00:21:47] Reloading HAProxy...
    [2026-12-16 00:21:47] HAProxy reload command completed successfully.
    [2026-12-16 00:21:47] ==================================================
    [2026-12-16 00:21:47] Cloudflare IP list updated successfully.
    [2026-12-16 00:21:47] Destination: /etc/haproxy/lists/cloudflare-ips.txt
    [2026-12-16 00:21:47] IPv4 Networks: 15
    [2026-12-16 00:21:47] IPv6 Networks: 7
    [2026-12-16 00:21:47] Total Networks: 22
    [2026-12-16 00:21:47] HAProxy reload completed.
    [2026-12-16 00:21:47] ==================================================

