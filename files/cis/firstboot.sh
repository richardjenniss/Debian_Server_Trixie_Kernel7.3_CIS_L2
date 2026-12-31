#!/bin/bash
# Runs once after installation, when all installer logs have been written.
set -euo pipefail
# Writes the rules that log blocked traffic. This cannot be done inside the installer.
ufw logging low
aideinit --yes --force
/usr/local/sbin/cis-harden --log-permissions
mkdir -p /var/lib/cis
touch /var/lib/cis/firstboot-done
