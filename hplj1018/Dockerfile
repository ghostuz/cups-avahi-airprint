# Derived image for HP LaserJet 1018 and other firmware-download (ZJS)
# printers: adds the sihp1018.dl firmware plus a supervisor daemon that
# re-downloads it after every printer power-on.
#
# Build from the repo root:
#   docker build -f hplj1018/Dockerfile --build-arg BASE_IMAGE=... .
#
# The base image already builds foo2zjs from source but ships no firmware.
# sihp1018.dl is proprietary HP firmware (Copyright Hewlett-Packard)
# redistributed by the foo2zjs project; see foo2zjs COPYING.

ARG BASE_IMAGE=ghcr.io/pocho-labs/cups-avahi-airprint:latest
FROM ${BASE_IMAGE}

# Alpine sets SystemGroup lpadmin in cups-files.conf (CUPS 2.4 reads it
# there, not cupsd.conf), which blocks root over the unix socket and would
# break the firmware supervisor's cupsenable/cupsdisable gating.  Applied
# here so the derived image works from any base, including published ghcr
# images built before the fix.
RUN sed -i 's/^SystemGroup .*/SystemGroup lpadmin root/' /etc/cups/cups-files.conf

# Also listen on 9100 (AppSocket/JetDirect) and 515 (LPD): some Android
# OEM print dialogs' manual "add by IP" only probes those ports.  cupsd
# speaks both protocols natively; jobs go to the default queue.
RUN sed -i 's|^Listen /run/cups/cups.sock|Listen /run/cups/cups.sock\nListen 0.0.0.0:9100\nListen 0.0.0.0:515|' /etc/cups/cupsd.conf

# Move cupsd off 631 to 632: the ipp-proxy owns 631 and rewrites the
# Mopria-style /ipp/print and /ipp/printer paths to the real queue path
# (CUPS has no such paths; Android manual "add by IP" probes only them).
RUN sed -i 's/^Listen 0.0.0.0:631$/Listen 0.0.0.0:632/' /etc/cups/cupsd.conf

# Never auto-retry a failed job: on this host-based printer a mid-job
# failure means the printer reset and lost the stream - retry-job would
# reprint the whole document (JobRetryLimit 20 turned one 1-page job
# into 38 sheets).  Enforced here so the derived image works from any
# base, including ghcr images with the old retry-job default.
RUN sed -i 's/^ErrorPolicy .*/ErrorPolicy abort-job/; s/^JobRetryLimit .*/JobRetryLimit 1/' /etc/cups/cupsd.conf

# Fetch the firmware tarball (same mirror the base image uses for foo2zjs)
# and convert sihp1018.img to the downloadable sihp1018.dl with foo2zjs'
# own arm2hpdl tool.
RUN set -eux; \
    command -v gcc >/dev/null 2>&1 || apk add --no-cache build-base; \
    mkdir -p /usr/share/hplj1018/firmware /tmp/fwbuild; \
    cd /tmp/fwbuild; \
    wget -q https://foo2zjs.linkevich.net/foo2zjs/foo2zjs.tar.gz; \
    tar xzf foo2zjs.tar.gz; \
    wget -q http://foo2zjs.linkevich.net/foo2zjs/firmware/sihp1018.tar.gz; \
    tar xzf sihp1018.tar.gz; \
    gcc -O2 -o arm2hpdl foo2zjs/arm2hpdl.c; \
    ./arm2hpdl sihp1018.img > /usr/share/hplj1018/firmware/sihp1018.dl; \
    test "$(stat -c %s /usr/share/hplj1018/firmware/sihp1018.dl)" -gt 100000; \
    head -c 32 /usr/share/hplj1018/firmware/sihp1018.dl | grep -q 'PJL'; \
    rm -rf /tmp/fwbuild

COPY hplj1018/hplj1018-firmware /usr/local/sbin/hplj1018-firmware
COPY hplj1018/ipp-proxy.py /usr/local/sbin/ipp-proxy.py
COPY hplj1018/entrypoint.sh /root/run_cups_fw.sh
RUN chmod +x /usr/local/sbin/hplj1018-firmware /usr/local/sbin/ipp-proxy.py /root/run_cups_fw.sh

CMD ["/root/run_cups_fw.sh"]
