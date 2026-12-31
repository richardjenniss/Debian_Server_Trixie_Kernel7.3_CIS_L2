#!/bin/sh
# Runs in the installer before partitioning: adds the disk and boot loader password questions.
set -e
mkdir -p /lib/partman/init.d
cp /cdrom/cis/ask.sh /lib/partman/init.d/01cis_ask
chmod 755 /lib/partman/init.d/01cis_ask
