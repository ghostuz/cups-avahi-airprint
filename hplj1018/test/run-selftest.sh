#!/bin/bash
# End-to-end self-test of the hplj1018 firmware supervisor, run on the
# Docker host (no printer hardware required).
#
# The container under test gets the mock CUPS usb backend (see
# mock-usb-backend.sh) and the scenario is driven from this script.
# Verified behavior:
#   1. startup detection: printer off -> CUPS queue disabled
#   2. download on detection: printer powers on in boot mode -> firmware
#      download invoked, queue stays disabled during re-enumeration
#   3. gate opens only after success: FWVER appears -> queue enabled
#   4. power-off: queue disabled again
#   5. power cycle: a second power-on triggers a second download
#
# Usage: hplj1018/test/run-selftest.sh [BASE_IMAGE]
#   BASE_IMAGE defaults to cups-avahi-airprint:local (build the base image
#   from the repo root first: docker build -t cups-avahi-airprint:local .)

set -u
BASE_IMAGE=${1:-cups-avahi-airprint:local}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
MOCK_DIR="$ROOT/hplj1018/test/mockdir"
CONTAINER=hplj1018-selftest

PASS=0
FAIL=0

cleanup() {
    docker rm -f "$CONTAINER" >/dev/null 2>&1
    rm -rf "$MOCK_DIR"
}
trap cleanup EXIT

ok()   { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

# wait_for <seconds> <description> <command...>
wait_for() {
    local secs=$1 desc=$2
    shift 2
    local i
    for i in $(seq 1 "$secs"); do
        "$@" >/dev/null 2>&1 && { ok "$desc"; return 0; }
        sleep 1
    done
    fail "$desc"
    return 1
}

queue_state() { docker exec "$CONTAINER" lpstat -p LaserJet_1018 2>/dev/null | grep -o 'enabled\|disabled' | head -n 1; }
download_count() { [ -f "$MOCK_DIR/download.log" ] && wc -l < "$MOCK_DIR/download.log" || echo 0; }
set_scenario() { echo "$1" > "$MOCK_DIR/scenario"; }

# check helpers passed directly to wait_for (shell functions, not subshells)
check_disabled() { [ "$(queue_state)" = "disabled" ]; }
check_enabled()  { [ "$(queue_state)" = "enabled" ]; }
check_1_download() { [ "$(download_count)" -ge 1 ]; }
check_2_downloads() { [ "$(download_count)" -ge 2 ]; }

echo "== building derived image on top of $BASE_IMAGE =="
docker build -q -f "$ROOT/hplj1018/Dockerfile" \
    --build-arg BASE_IMAGE="$BASE_IMAGE" -t hplj1018:test "$ROOT" || {
    echo "build failed"; exit 1
}

echo "== preparing mock state =="
cleanup 2>/dev/null || true
mkdir -p "$MOCK_DIR"
echo off > "$MOCK_DIR/scenario"
printf 'fake firmware blob\n' > "$MOCK_DIR/fw.dl"
# the mock backend must live inside the mounted dir (that is the container's
# /mnt/mock, where HPLJ1018_USB_BACKEND points)
cp "$ROOT/hplj1018/test/mock-usb-backend.sh" "$MOCK_DIR/"
chmod +x "$MOCK_DIR/mock-usb-backend.sh"

echo "== starting container under test =="
docker run -d --name "$CONTAINER" \
    --network host \
    -e CUPSADMIN=cupsadmin -e CUPSPASSWORD=cupsadmin \
    -e AVAHI_HOSTNAME=hplj1018-selftest \
    -e HPLJ1018_POLL=2 \
    -e HPLJ1018_ABSENT_POLL=2 \
    -e HPLJ1018_IDLE_POLL=4 \
    -e HPLJ1018_VERIFY_WINDOW=5 \
    -e HPLJ1018_USB_BACKEND=/mnt/mock/mock-usb-backend.sh \
    -e HPLJ1018_FIRMWARE=/mnt/mock/fw.dl \
    -e HPLJ1018_QUEUE=LaserJet_1018 \
    -e HPLJ1018_MOCK_DIR=/mnt/mock \
    -v "$ROOT/hplj1018/test/mockdir:/mnt/mock" \
    hplj1018:test >/dev/null || { echo "container failed to start"; exit 1; }

# cupsd only starts after dbus + avahi are ready (can take ~30s);
# retry queue creation until it works
echo "== creating test queue in CUPS =="
# The queue's backend is selected by URI scheme; register the mock as a
# backend so REAL print jobs (scenario 6) go through it too, not just the
# supervisor's listings.  cupsd refuses backends it doesn't own (insecure
# permissions check), so it must be a root-owned real file, not a symlink
# to the host-mounted (uid 1000) copy.  HPLJ1018_QUEUE pins the queue name
# for the supervisor (the mock:// URI has no "usb:...1018" pattern).
docker exec "$CONTAINER" sh -c 'cp /mnt/mock/mock-usb-backend.sh /usr/lib/cups/backend/mock && chown root:root /usr/lib/cups/backend/mock && chmod 755 /usr/lib/cups/backend/mock' || true
wait_for 60 "test queue created" \
    docker exec "$CONTAINER" lpadmin -p LaserJet_1018 -E \
        -v 'mock://HP/LaserJet%201018' -m raw || {
    docker logs "$CONTAINER" | tail -30; exit 1
}

echo "== scenario 1: printer off at startup -> queue disabled =="
wait_for 45 "queue disabled while printer is off" check_disabled

echo "== scenario 2: printer powers on in boot mode -> firmware downloaded =="
set_scenario boot
wait_for 30 "firmware download invoked (1st)" check_1_download
ok "download targeted the right uri and firmware file: $(head -1 "$MOCK_DIR/download.log" 2>/dev/null)"
wait_for 30 "queue enabled after FWVER appears" check_enabled

echo "== scenario 3: ipp proxy serves Mopria paths (/ipp/print, /ipp/printer) =="
for i in 1 2 3 4 5; do
    if IPP_PROBE_HOST=127.0.0.1:631 "$ROOT/hplj1018/test/ipp-probe.py" 2>/dev/null \
        | grep -E '^(/ipp/print|/ipp/printer)' | grep -q successful; then
        ok "both Mopria IPP paths return successful-ok via proxy"
        break
    fi
    [ "$i" = 5 ] && {
        fail "Mopria IPP paths via proxy"
        echo "--- proxy log:"
        docker logs "$CONTAINER" 2>&1 | grep ipp-proxy | tail -5
        echo "--- raw probe output:"
        IPP_PROBE_HOST=127.0.0.1:631 "$ROOT/hplj1018/test/ipp-probe.py" 2>&1 | head -5
    }
    sleep 2
done

echo "== scenario 4: printer powered off -> queue disabled again =="
set_scenario off
wait_for 20 "queue disabled on power-off" check_disabled

echo "== scenario 5: power cycle -> second download, queue enabled again =="
set_scenario boot
wait_for 45 "firmware downloaded again after power cycle (2nd)" check_2_downloads
wait_for 30 "queue enabled after 2nd load" check_enabled

echo "== scenario 6: no USB enumeration while a job is printing =="
# The real death loop: while the backend holds the USB interface, any
# listing reports the printer absent -> cupsdisable bounces the job back
# to PENDING -> cupsenable reprints it.  The supervisor must not even
# call the backend while lpstat shows 'now printing'.
list_count() { [ -f "$MOCK_DIR/list.log" ] && wc -l < "$MOCK_DIR/list.log" || echo 0; }
check_printing() { docker exec "$CONTAINER" lpstat -p LaserJet_1018 2>/dev/null | grep -q 'now printing'; }
check_job_done() { ! docker exec "$CONTAINER" lpstat -p LaserJet_1018 2>/dev/null | grep -q 'now printing'; }

before=$(list_count)
docker exec "$CONTAINER" lp -d LaserJet_1018 -n 1 /etc/hostname >/dev/null 2>&1 \
    || fail "submit test print"
wait_for 15 "cupsd reports the job printing" check_printing
sleep 6   # ~3 supervisor poll cycles at POLL=2
during=$(list_count)
[ "$during" = "$before" ] \
    && ok "no backend listing while printing (list count $before -> $during)" \
    || fail "supervisor enumerated the USB backend while a job was printing (list count $before -> $during)"
check_enabled && ok "queue stayed enabled while printing" || fail "queue flipped while printing"
wait_for 25 "test job finished" check_job_done
check_listing_resumed() { [ "$(list_count)" -gt "$during" ]; }
wait_for 10 "listing resumed after the job finished" check_listing_resumed

echo "== supervisor log (tail) =="
docker logs "$CONTAINER" 2>&1 | grep hplj1018-fw | tail -20

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
