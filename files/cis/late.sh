#!/bin/sh
# Runs in the installer once the system is installed in /target.
# A non-zero exit makes the installer show an error instead of finishing quietly.
set -e
install_file() { cp "$1" "/target$2"; chown 0:0 "/target$2"; chmod "$3" "/target$2"; }
install_file /cdrom/cis/harden.sh /usr/local/sbin/cis-harden 0750
install_file /cdrom/cis/firstboot.sh /usr/local/sbin/cis-firstboot 0750
install_file /cdrom/cis/cis-firstboot.service /etc/systemd/system/cis-firstboot.service 0644
install_file /cdrom/cis/level /etc/cis-level 0644
if [ -f /cdrom/cis/debian-backports.sources ]; then
	install_file /cdrom/cis/debian-backports.sources /etc/apt/sources.list.d/debian-backports.sources 0644
fi
if [ -s /tmp/cis-grub-password ]; then
	(umask 077; cp /tmp/cis-grub-password /target/root/.cis-grub-password)
fi
rc=0
in-target /usr/local/sbin/cis-harden --installer || rc=$?
rm -f /target/root/.cis-grub-password /tmp/cis-grub-password
exit $rc
