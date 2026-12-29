#!/bin/sh
# Mock CUPS usb backend for testing the hplj1018 firmware supervisor without
# a real printer.
#
# Listing mode (no arguments): prints one fake printer line, driven by the
# scenario file.  The 1284 device id contains "FWVER:" only in the "loaded"
# scenario - exactly like the real 1018 in boot vs. loaded mode.
#
# Download mode (6+ arguments): records the invocation and advances the
# scenario through a brief "booting" phase during which the printer reports
# absent, mimicking the real printer's re-enumeration after a firmware load.
#
# Scenario file: $HPLJ1018_MOCK_DIR/scenario  -> off | boot | loaded
# Booting counter: $HPLJ1018_MOCK_DIR/booting -> listings to stay absent

MOCK_DIR=${HPLJ1018_MOCK_DIR:-/tmp/hplj1018-mock}
mkdir -p "$MOCK_DIR"

if [ "$#" -eq 0 ]; then
    echo list >> "$MOCK_DIR/list.log"
    scenario=$(cat "$MOCK_DIR/scenario" 2>/dev/null || echo off)
    if [ "$scenario" = "booting" ]; then
        n=$(cat "$MOCK_DIR/booting" 2>/dev/null || echo 0)
        n=$((n - 1))
        if [ "$n" -le 0 ]; then
            echo loaded > "$MOCK_DIR/scenario"
            scenario=loaded
        else
            echo "$n" > "$MOCK_DIR/booting"
        fi
    fi
    case "$scenario" in
        off)
            exit 0
            ;;
        boot)
            printf 'direct usb://HP/LaserJet%%201018?serial=MOCK "HP LaserJet 1018" "HP LaserJet 1018" "MFG:Hewlett-Packard;MDL:hp LaserJet 1018;CMD:ACL;CLS:PRINTER;DES:hp LaserJet 1018;"\n'
            ;;
        loaded)
            printf 'direct usb://HP/LaserJet%%201018?serial=MOCK "HP LaserJet 1018" "HP LaserJet 1018" "MFG:Hewlett-Packard;MDL:hp LaserJet 1018;CMD:ACL;CLS:PRINTER;DES:hp LaserJet 1018;FWVER:20050101;"\n'
            ;;
    esac
    exit 0
fi

# A real print job holds the device for a while (like the real backend:
# the interface stays claimed for the whole job, so concurrent listings
# must NOT be attempted).  Downloads exit immediately; the printer resets.
if [ "$6" != "${HPLJ1018_FIRMWARE:-/usr/share/hplj1018/firmware/sihp1018.dl}" ]; then
    printf 'job uri=%s file=%s\n' "${DEVICE_URI:-}" "$6" >> "$MOCK_DIR/job.log"
    echo loaded > "$MOCK_DIR/scenario"
    sleep 12
    exit 0
fi

# Download invocation: backend job-id user title copies options file
printf 'download uri=%s file=%s\n' "${DEVICE_URI:-}" "$6" >> "$MOCK_DIR/download.log"
echo 2 > "$MOCK_DIR/booting"
echo booting > "$MOCK_DIR/scenario"
exit 0
