#!/bin/sh
# Start the HP LaserJet 1018 firmware supervisor alongside the stock
# entrypoint.  The supervisor is a long-running daemon, not a one-shot:
# it keeps watching the USB bus so a printer power cycle triggers another
# firmware download and the CUPS queue stays gated meanwhile.
#
# Also start the IPP path proxy: it owns port 631 and rewrites the
# Mopria-style /ipp/print + /ipp/printer paths (used by Android manual
# "add by IP") to the real queue path on cupsd's port 632.
exec 2>&1
echo "Starting hplj1018 firmware supervisor"
/usr/local/sbin/hplj1018-firmware &
echo "Starting ipp proxy (631 -> cupsd:632)"
/usr/local/sbin/ipp-proxy.py &
exec /root/run_cups.sh
