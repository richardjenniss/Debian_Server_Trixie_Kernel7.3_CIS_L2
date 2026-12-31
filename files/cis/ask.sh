#!/bin/sh
# Installed as a partman init hook, right after the user account questions.
. /usr/share/debconf/confmodule
OUT=/tmp/cis-grub-password

# Choose the disk here. With several disks the installer would otherwise offer
# layouts without the separate file systems that CIS asks for.
if db_get partman-auto/disk && [ -z "$RET" ]; then
	medium=$(sed -n 's#^\(/dev/[^ ]*\) /cdrom .*#\1#p' /proc/mounts | head -n 1)
	choices= first= count=0
	for dev in $(list-devices disk); do
		case "$medium" in "$dev"*) continue ;; esac # the installation USB stick
		sys=/sys/block/$(basename "$dev")
		size=$(($(cat "$sys/size") / 1953125)) # 512-byte sectors to GB
		[ "$size" -gt 0 ] || continue
		model=$(cat "$sys/device/model" 2>/dev/null | tr -d ',\\' | sed 's/ *$//')
		choices="${choices:+$choices, }$dev ($size GB${model:+ $model})"
		first=${first:-$dev}
		count=$((count + 1))
	done
	if [ "$count" -gt 1 ]; then
		db_x_loadtemplatefile /cdrom/cis/cis.templates cis
		db_subst cis/disk CHOICES "$choices"
		db_fset cis/disk seen false
		db_input critical cis/disk || true
		db_go || true
		db_get cis/disk
		first=${RET%% *}
	fi
	if [ -n "$first" ]; then
		db_set partman-auto/disk "$first"
		db_set grub-installer/bootdev "$first" # used on BIOS systems
	fi
fi

[ -s "$OUT" ] && exit 0

# A value given on the kernel command line or in a preseed file skips the question.
PRE=
if db_get cis/grub-password; then PRE=$RET; fi
db_x_loadtemplatefile /cdrom/cis/cis.templates cis

PW=$PRE
while [ "${#PW}" -lt 14 ]; do
	db_set cis/grub-password ""
	db_set cis/grub-password-again ""
	db_fset cis/grub-password seen false
	db_fset cis/grub-password-again seen false
	db_input critical cis/grub-password || true
	db_input critical cis/grub-password-again || true
	db_go || true
	db_get cis/grub-password; PW=$RET
	db_get cis/grub-password-again
	if [ "$PW" != "$RET" ] || [ "${#PW}" -lt 14 ]; then
		PW=
		db_fset cis/grub-password-bad seen false
		db_input critical cis/grub-password-bad || true
		db_go || true
	fi
done
(umask 077; printf '%s\n' "$PW" > "$OUT")
db_set cis/grub-password ""
db_set cis/grub-password-again ""
exit 0
