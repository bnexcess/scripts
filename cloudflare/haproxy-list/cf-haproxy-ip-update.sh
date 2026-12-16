#!/bin/bash
#
# Cloudflare IP List Updater
# Version: 1.3.0
#
# Only update when CIDR ranges are added or removed.
# Validate HAProxy configuration before reloading.
# Automatically roll back on failure.
#

set -euo pipefail

DEST="/etc/haproxy/lists/cloudflare-ips.txt"
IPV4_URL="https://www.cloudflare.com/ips-v4"
IPV6_URL="https://www.cloudflare.com/ips-v6"
LOCK="/var/lock/update-cloudflare-ips.lock"

MIN_IPV4=10
MIN_IPV6=5

HAPROXY_SERVICE="haproxy"
HAPROXY_TEST=(
    haproxy -c
    -f /etc/haproxy/conf
    -f /etc/haproxy/conf.d
)

umask 022

# ============================================================
# FUNCTIONS
# ============================================================

log()
{
    printf "[%s] %s\n" "$(date '+%F %T')" "$*"
}

die()
{
    log "ERROR: $*" >&2
    exit 1
}

rollback()
{
    log "Rolling back Cloudflare IP list..."

    if (( HAD_ORIGINAL == 1 )); then

        cp -p "${DEST}.bak" "${TMP_DIR}/rollback.txt" ||
            die "CRITICAL: Unable to prepare rollback file."

        mv -f "${TMP_DIR}/rollback.txt" "$DEST" ||
            die "CRITICAL: Unable to restore previous IP list."

        if command -v restorecon >/dev/null 2>&1; then
            restorecon "$DEST" ||
                log "WARNING: Unable to restore SELinux context."
        fi

    else

        rm -f "$DEST" ||
            die "CRITICAL: Unable to remove new IP list."

    fi

    log "Previous configuration restored."
}

# ============================================================
# INITIALIZATION
# ============================================================

[[ $EUID -eq 0 ]] || die "Script must be run as root."

for cmd in curl python3 flock mktemp comm sort haproxy systemctl; do
    command -v "$cmd" >/dev/null 2>&1 ||
        die "Missing dependency: $cmd"
done

# Prevent concurrent execution.
exec 9>"$LOCK"
flock -n 9 || die "Another update is already running."

mkdir -p "$(dirname "$DEST")"

# Temporary directory on the same filesystem.
TMP_DIR=$(mktemp -d "$(dirname "$DEST")/.cloudflare-XXXXXX")

trap 'rm -rf -- "$TMP_DIR"' EXIT
trap 'exit 1' HUP INT TERM

IPV4="${TMP_DIR}/ipv4.txt"
IPV6="${TMP_DIR}/ipv6.txt"
COMBINED="${TMP_DIR}/cloudflare-ips.txt"
OLD_SORTED="${TMP_DIR}/old-sorted.txt"
NEW_SORTED="${TMP_DIR}/new-sorted.txt"
FINAL="${TMP_DIR}/final.txt"

HAD_ORIGINAL=0

log "=================================================="
log "Starting Cloudflare IP list update"
log "=================================================="

# ============================================================
# DOWNLOAD CLOUDFLARE IP RANGES
# ============================================================

log "Downloading Cloudflare IPv4 ranges..."

curl -fsSL \
    --connect-timeout 10 \
    --max-time 30 \
    --retry 3 \
    "$IPV4_URL" -o "$IPV4" ||
    die "IPv4 download failed."

log "Downloading Cloudflare IPv6 ranges..."

curl -fsSL \
    --connect-timeout 10 \
    --max-time 30 \
    --retry 3 \
    "$IPV6_URL" -o "$IPV6" ||
    die "IPv6 download failed."

[[ -s "$IPV4" ]] || die "IPv4 list is empty."
[[ -s "$IPV6" ]] || die "IPv6 list is empty."

# ============================================================
# VALIDATE DOWNLOADED IP RANGES
# ============================================================

log "Validating downloaded IP ranges..."

if ! python3 - "$IPV4" "$IPV6" "$MIN_IPV4" "$MIN_IPV6" \
    > "$COMBINED" <<'PY'
import sys
import ipaddress

def validate(filename, family, minimum):
    networks = set()

    with open(filename) as source:
        for line in source:
            line = line.strip()

            if not line:
                continue

            try:
                if "/" not in line:
                    raise ValueError("Missing CIDR prefix")

                network = ipaddress.ip_network(line, strict=True)

                if network.version != family:
                    raise ValueError("Incorrect IP address family")

                if not network.is_global or network.is_multicast:
                    raise ValueError("Non-public network")

                if network.prefixlen == 0:
                    raise ValueError("Unsafe network prefix")

                networks.add(network)

            except ValueError as error:
                sys.exit("Invalid entry {}: {}".format(line, error))

    if len(networks) < minimum:
        sys.exit("Insufficient IPv{} ranges: {}".format(
            family, len(networks)
        ))

    sys.stderr.write(
        "Validated IPv{} ranges: {}\n".format(
            family, len(networks)
        )
    )

    return sorted(networks)

ipv4 = validate(sys.argv[1], 4, int(sys.argv[3]))
ipv6 = validate(sys.argv[2], 6, int(sys.argv[4]))

for network in ipv4 + ipv6:
    print(network)
PY
then
    die "Cloudflare IP validation failed. Existing list preserved."
fi

[[ -s "$COMBINED" ]] || die "Combined IP list is empty."

TOTAL=$(wc -l < "$COMBINED")

log "Successfully validated $TOTAL Cloudflare IP ranges."

# ============================================================
# COMPARE EXISTING AND DOWNLOADED IP RANGES
# ============================================================

if [[ -f "$DEST" ]]; then

    HAD_ORIGINAL=1

    # Normalize existing CIDRs and ignore comments.
    # This also ignores the generated timestamp.

    if ! python3 - "$DEST" > "$OLD_SORTED" <<'PY'
import sys
import ipaddress

networks = set()

with open(sys.argv[1]) as source:
    for line in source:
        line = line.split("#", 1)[0].strip()

        if not line:
            continue

        try:
            network = ipaddress.ip_network(line, strict=False)
            networks.add(str(network))

        except ValueError as error:
            sys.exit("Invalid existing entry {}: {}".format(
                line, error
            ))

for network in sorted(networks):
    print(network)
PY
    then
        die "Unable to validate existing IP list."
    fi

    LC_ALL=C sort -u -o "$OLD_SORTED" "$OLD_SORTED"
    LC_ALL=C sort -u "$COMBINED" > "$NEW_SORTED"

    ADDED=$(LC_ALL=C comm -13 "$OLD_SORTED" "$NEW_SORTED")
    REMOVED=$(LC_ALL=C comm -23 "$OLD_SORTED" "$NEW_SORTED")

    if [[ -z "$ADDED" && -z "$REMOVED" ]]; then

        log "No IP ranges added or removed."
        log "Update not required."
        log "HAProxy reload not required."

        exit 0

    fi

    if [[ -n "$ADDED" ]]; then

        log "New Cloudflare IP ranges detected:"

        while IFS= read -r ip; do
            log "  ADDED: $ip"
        done <<< "$ADDED"

    fi

    if [[ -n "$REMOVED" ]]; then

        log "Removed Cloudflare IP ranges detected:"

        while IFS= read -r ip; do
            log "  REMOVED: $ip"
        done <<< "$REMOVED"

    fi

else

    log "Existing Cloudflare IP list not found."
    log "Creating new IP list."

fi

# ============================================================
# GENERATE FINAL FILE WITH HEADER
# ============================================================

IPV4_COUNT=$(grep -c '^[0-9][0-9]*\.' "$COMBINED" || true)
IPV6_COUNT=$(grep -c ':' "$COMBINED" || true)

{
    echo "# =================================================="
    echo "# Cloudflare IPv4 and IPv6 Networks"
    echo "# Generated on: $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "# IPv4 Networks: $IPV4_COUNT"
    echo "# IPv6 Networks: $IPV6_COUNT"
    echo "# Total Networks: $TOTAL"
    echo "#"
    echo "# Sources:"
    echo "# $IPV4_URL"
    echo "# $IPV6_URL"
    echo "#"
    echo "# Automatically generated. Do not edit manually."
    echo "# =================================================="
    echo
    cat "$COMBINED"
} > "$FINAL"

chmod 644 "$FINAL"
chown root:root "$FINAL"

# ============================================================
# BACKUP EXISTING FILE
# ============================================================

if (( HAD_ORIGINAL == 1 )); then

    cp -p "$DEST" "${DEST}.bak" ||
        die "Unable to back up existing IP list."

    log "Previous list backed up to ${DEST}.bak"

fi

# ============================================================
# INSTALL NEW IP LIST
# ============================================================

log "Installing updated Cloudflare IP list..."

mv -f "$FINAL" "$DEST" ||
    die "Unable to install new IP list."

if command -v restorecon >/dev/null 2>&1; then

    if ! restorecon "$DEST"; then
        rollback
        die "Unable to restore SELinux context."
    fi

fi

# ============================================================
# VALIDATE HAPROXY CONFIGURATION
# ============================================================

log "Testing HAProxy configuration..."
log "Command: ${HAPROXY_TEST[*]}"

if TEST_OUTPUT=$("${HAPROXY_TEST[@]}" 2>&1); then

    log "$TEST_OUTPUT"
    log "HAProxy configuration is valid."

else

    log "$TEST_OUTPUT"
    log "ERROR: HAProxy configuration validation failed."

    rollback

    die "Update aborted. HAProxy was not reloaded."

fi

# ============================================================
# RELOAD HAPROXY
# ============================================================

log "Reloading HAProxy..."

if RELOAD_OUTPUT=$(systemctl reload "$HAPROXY_SERVICE" 2>&1); then

    [[ -z "$RELOAD_OUTPUT" ]] || log "$RELOAD_OUTPUT"

    log "HAProxy reload command completed successfully."

else

    log "$RELOAD_OUTPUT"
    log "ERROR: HAProxy reload failed."

    rollback

    log "Validating restored configuration..."

    if TEST_OUTPUT=$("${HAPROXY_TEST[@]}" 2>&1); then

        log "$TEST_OUTPUT"
        log "Reloading previous HAProxy configuration..."

        if systemctl reload "$HAPROXY_SERVICE"; then
            log "Previous HAProxy configuration reloaded."
        else
            die "CRITICAL: HAProxy rollback reload failed."
        fi

    else

        log "$TEST_OUTPUT"
        die "CRITICAL: Restored HAProxy configuration is invalid."

    fi

    die "Update failed. Previous IP list restored."

fi

# ============================================================
# COMPLETION
# ============================================================

log "=================================================="
log "Cloudflare IP list updated successfully."
log "Destination: $DEST"
log "IPv4 Networks: $IPV4_COUNT"
log "IPv6 Networks: $IPV6_COUNT"
log "Total Networks: $TOTAL"
log "HAProxy reload completed."
log "=================================================="

exit 0
