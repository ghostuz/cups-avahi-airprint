#!/bin/sh
# Start the HP LaserJet 1018 firmware supervisor alongside the stock
# entrypoint.  The supervisor is a long-running daemon, not a one-shot:
# it keeps watching the USB bus so a printer power cycle triggers another
# firmware download and the CUPS queue stays gated meanwhile.
exec 2>&1
echo "Starting hplj1018 firmware supervisor"
/usr/local/sbin/hplj1018-firmware &
exec /root/run_cups.sh
