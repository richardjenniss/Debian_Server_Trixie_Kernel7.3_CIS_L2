#!/bin/bash
# Applies CIS Debian Linux 13 Benchmark v1.1.0, Level 1 or Level 2 - Server.
# The level is read from /etc/cis-level.
# Run by the installer. Safe to run again later as root: cis-harden
# Numbers in comments are benchmark control numbers.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

MODE=${1:-}
LEVEL=$(cat /etc/cis-level 2>/dev/null || echo 1)
SSH_GROUP=sshusers
SU_GROUP=sugroup
BANNER='Authorized users only. All activity may be monitored and reported.'

say() { echo "cis-harden: $*"; }
trap 'say "FAILED at line $LINENO"' ERR
[ "$(id -u)" -eq 0 ] || { say "run as root"; exit 1; }

put() { # put MODE PATH : write stdin to PATH, owned by root
	mkdir -p "$(dirname "$2")"
	cat > "$2"
	chown root:root "$2"
	chmod "$1" "$2"
}
installed() { [ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null)" = installed ]; }

log_permissions() { # 6.1.3.1
	local f d b
	while IFS= read -r -d '' f; do
		d=$(dirname "$f"); b=$(basename "$f")
		case "$d/$b" in
			*/apt/*) chmod u-x,go-wx "$f" ;;
			*/lastlog*|*/wtmp*|*/btmp*|*/README) chmod ug-x,o-wx "$f" ;;
			*) chmod u-x,g-wx,o-rwx "$f" ;;
		esac
	done < <(find /var/log -type f -print0)
}
if [ "$MODE" = --log-permissions ]; then log_permissions; exit 0; fi

case $LEVEL in
	1) L2_MODULES=() ;;
	2) L2_MODULES=(overlay squashfs udf) ;;
	*) say "unknown level in /etc/cis-level: $LEVEL"; exit 1 ;;
esac

### 1.1.1, 3.2 Kernel modules
{
	echo '# CIS 1.1.1.x and 3.2.x: modules that must not be available'
	for m in cramfs freevxfs hfs hfsplus jffs2 firewire-core usb-storage \
		atm can dccp rds sctp tipc "${L2_MODULES[@]}"; do
		printf 'install %s /bin/false\nblacklist %s\n' "$m" "$m"
	done
} | put 0644 /etc/modprobe.d/60-cis.conf

# 3.1.2 Wireless, unless it carries the only route to the network
for w in /sys/class/net/*/wireless; do
	[ -d "$w" ] || continue
	ifc=$(basename "$(dirname "$w")")
	if ip route show default 2>/dev/null | grep -qw "dev $ifc"; then
		say "WARNING: $ifc is wireless and in use, left enabled (3.1.2)"
		continue
	fi
	drv=$(basename "$(readlink -f "/sys/class/net/$ifc/device/driver/module")")
	printf 'install %s /bin/false\nblacklist %s\n' "$drv" "$drv" >> /etc/modprobe.d/60-cis.conf
done

### 1.1.2 Mount options
awk '
	function need(o,   i, n, a, w) {
		n = split(o, w, ",")
		for (i = 1; i <= n; i++) if (("," $4 ",") !~ ("," w[i] ",")) $4 = $4 "," w[i]
	}
	/^[[:space:]]*#/ || NF < 4 { print; next }
	$2 == "/tmp" { tmp = 1; need("nodev,nosuid,noexec") }
	$2 == "/dev/shm" { shm = 1; need("nodev,nosuid,noexec") }
	$2 == "/home" || $2 == "/var" { need("nodev,nosuid") }
	$2 == "/var/tmp" || $2 == "/var/log" || $2 == "/var/log/audit" { need("nodev,nosuid,noexec") }
	{ print }
	END {
		if (!tmp) print "tmpfs /tmp tmpfs defaults,rw,nosuid,nodev,noexec,relatime 0 0"
		if (!shm) print "tmpfs /dev/shm tmpfs defaults,rw,nosuid,nodev,noexec,relatime 0 0"
	}' /etc/fstab > /etc/fstab.cis
cat /etc/fstab.cis > /etc/fstab
rm -f /etc/fstab.cis

### 1.2 Package sources
put 0644 /etc/apt/apt.conf.d/60-cis <<'EOF'
// CIS 1.2.1.12 - 1.2.1.15
Acquire::AllowInsecureRepositories "0";
Acquire::AllowWeakRepositories "0";
Acquire::AllowDowngradeToInsecureRepositories "0";
Acquire::Check-Date "true";
EOF
if [ "$LEVEL" = 2 ]; then # 1.2.1.2
	printf '%s\n' '// CIS 1.2.1.2' 'APT::Install-Recommends "0";' 'APT::Install-Suggests "0";' |
		put 0644 /etc/apt/apt.conf.d/60-cis-level2
fi
if [ "$MODE" = --installer ]; then
	put 0644 /etc/apt/sources.list.d/debian.sources <<'EOF'
Types: deb
URIs: https://deb.debian.org/debian
Suites: trixie trixie-updates
Components: main non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: https://deb.debian.org/debian-security
Suites: trixie-security
Components: main non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
	rm -f /etc/apt/sources.list /etc/apt/apt.conf.d/00InstallRecommends
	# 1.2.2.1 Updates, when Debian can be reached
	if apt-get -o Acquire::Retries=1 -o Acquire::https::Timeout=20 -o APT::Update::Error-Mode=any update; then
		apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade
		say "updates installed"
	else
		say "WARNING: no access to deb.debian.org, updates NOT installed (1.2.2.1)"
	fi
fi
mkdir -p /etc/apt/auth.conf.d /etc/apt/trusted.gpg.d
chown root:root /etc/apt/auth.conf.d /etc/apt/trusted.gpg.d /etc/apt/sources.list.d /usr/share/keyrings
chmod 0755 /etc/apt/auth.conf.d /etc/apt/trusted.gpg.d /etc/apt/sources.list.d /usr/share/keyrings
find /etc/apt/auth.conf.d -type f -exec chmod u-x,g-wx,o-rwx {} +

### 1.3 AppArmor
systemctl enable apparmor.service

### 1.5.6, 2.1, 2.2, 3.1.3 Software that must not be present
remove=()
for p in prelink apport autofs avahi-daemon isc-dhcp-server kea-dhcp4-server kea-dhcp6-server \
	bind9 dnsmasq vsftpd slapd dovecot-core cyrus-imapd nfs-kernel-server ypserv nis cups \
	rpcbind rsync samba snmpd telnetd inetutils-telnetd tftpd-hpa squid apache2 nginx xinetd \
	rsh-client rsh-redone-client talk inetutils-talk telnet inetutils-telnet telnet-ssl \
	ldap-utils ftp tnftp atftp inetutils-ftp ftp-ssl bluez systemd-timesyncd; do
	if installed "$p"; then remove+=("$p"); fi
done
if [ ${#remove[@]} -gt 0 ]; then apt-get -y purge "${remove[@]}"; fi
systemctl mask bluetooth.service

### 1.5 Process hardening
put 0644 /etc/sysctl.d/60-cis.conf <<'EOF'
# CIS 1.3.1.4, 1.5.x
fs.protected_symlinks = 1
kernel.apparmor_restrict_unprivileged_unconfined = 1
fs.protected_hardlinks = 1
fs.suid_dumpable = 0
kernel.yama.ptrace_scope = 1
kernel.dmesg_restrict = 1
kernel.kptr_restrict = 2
kernel.randomize_va_space = 2
# CIS 3.3.1.x
net.ipv4.ip_forward = 0
net.ipv4.conf.all.forwarding = 0
net.ipv4.conf.default.forwarding = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.icmp_ignore_bogus_error_responses = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.secure_redirects = 0
net.ipv4.conf.default.secure_redirects = 0
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.*.rp_filter = 1
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.route_localnet = 0
# CIS 3.3.2.x
net.ipv6.conf.all.forwarding = 0
net.ipv6.conf.default.forwarding = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv6.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_ra = 0
net.ipv6.conf.default.accept_ra = 0
EOF
put 0644 /etc/security/limits.d/60-cis.conf <<'EOF'
# CIS 1.5.10
* hard core 0
EOF
for f in /etc/security/limits.conf /etc/security/limits.d/*.conf; do
	sed -ri 's/^(\s*\*\s+hard\s+core\s+([1-9]|unlimited|infinity|-1).*)$/# CIS 1.5.10: \1/' "$f"
done
put 0644 /etc/systemd/coredump.conf.d/60-coredump.conf <<'EOF'
# CIS 1.5.11, 1.5.12
[Coredump]
ProcessSizeMax=0
Storage=none
EOF

### 1.6 Banners
for f in /etc/motd /etc/issue /etc/issue.net; do echo "$BANNER" | put 0644 "$f"; done
for f in /etc/pam.d/sshd /etc/pam.d/login; do # 1.6.4
	[ -f "$f" ] && sed -ri 's|^(session\s+\S+\s+pam_motd\.so.*motd=/run/motd\.dynamic.*)$|# CIS 1.6.4: \1|' "$f"
done

### 2.3 Time synchronisation
if ! grep -q '^user _chrony' /etc/chrony/chrony.conf; then
	printf '\n# CIS 2.3.3.2\nuser _chrony\n' >> /etc/chrony/chrony.conf
fi
systemctl enable chrony.service
systemctl mask systemd-timesyncd.service

### 2.4 Job schedulers
systemctl enable cron.service
chown root:root /etc/crontab; chmod 0600 /etc/crontab
for d in hourly daily weekly monthly yearly d; do
	[ -d "/etc/cron.$d" ] || continue
	chown root:root "/etc/cron.$d"; chmod 0700 "/etc/cron.$d"
done
[ -e /etc/cron.allow ] || echo root > /etc/cron.allow
chown root:root /etc/cron.allow; chmod 0640 /etc/cron.allow
if installed at; then
	[ -e /etc/at.allow ] || echo root > /etc/at.allow
	chown root:root /etc/at.allow; chmod 0640 /etc/at.allow
	rm -f /etc/at.deny
fi

### 4.1 Firewall: deny incoming and routed, allow SSH
sed -ri 's/^DEFAULT_INPUT_POLICY=.*/DEFAULT_INPUT_POLICY="DROP"/; s/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="DROP"/' /etc/default/ufw
# ufw would otherwise override the values in /etc/sysctl.d at every start
sed -ri 's/^([[:space:]]*net\/)/# CIS, see \/etc\/sysctl.d\/60-cis.conf: \1/' /etc/ufw/sysctl.conf
if [ "$MODE" = --installer ]; then
	# The ufw command needs a running firewall, which the installer lacks.
	# These are the lines "ufw allow 22/tcp" writes.
	sed -i 's|^### RULES ###$|&\n\n### tuple ### allow tcp 22 0.0.0.0/0 any 0.0.0.0/0 in\n-A ufw-user-input -p tcp --dport 22 -j ACCEPT|' /etc/ufw/user.rules
	sed -i 's|^### RULES ###$|&\n\n### tuple ### allow tcp 22 ::/0 any ::/0 in\n-A ufw6-user-input -p tcp --dport 22 -j ACCEPT|' /etc/ufw/user6.rules
	grep -q 'dport 22' /etc/ufw/user.rules
	grep -q 'dport 22' /etc/ufw/user6.rules
fi
if [ "$LEVEL" = 2 ]; then # 4.1.4 Outgoing: DNS, web, time and DHCP renewal only
	sed -ri 's/^DEFAULT_OUTPUT_POLICY=.*/DEFAULT_OUTPUT_POLICY="DROP"/' /etc/default/ufw
	if [ "$MODE" = --installer ]; then
		allow_out() { # allow_out FILE CHAIN ANY PROTO PORT
			sed -i "s|^### RULES ###\$|&\n\n### tuple ### allow $4 $5 $3 any $3 out\n-A $2 -p $4 --dport $5 -j ACCEPT|" "$1"
			grep -q -- "-A $2 -p $4 --dport $5 -j ACCEPT" "$1"
		}
		for r in 'tcp 443' 'tcp 80' 'udp 123' 'tcp 53' 'udp 53'; do
			allow_out /etc/ufw/user.rules ufw-user-output 0.0.0.0/0 ${r}
			allow_out /etc/ufw/user6.rules ufw6-user-output ::/0 ${r}
		done
		allow_out /etc/ufw/user.rules ufw-user-output 0.0.0.0/0 udp 67
		allow_out /etc/ufw/user6.rules ufw6-user-output ::/0 udp 547
	fi
fi
sed -ri 's/^ENABLED=.*/ENABLED=yes/' /etc/ufw/ufw.conf
systemctl enable ufw.service

### 5.1 SSH server
getent group "$SSH_GROUP" >/dev/null || groupadd --system "$SSH_GROUP"
sed -i '/^# BEGIN CIS$/,/^# END CIS$/d' /etc/ssh/sshd_config
{
	cat <<EOF
# BEGIN CIS
# First match wins in sshd, so these lines take precedence over sshd_config.d.
AllowGroups $SSH_GROUP
Banner /etc/issue.net
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes192-ctr,aes128-ctr
KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org,ecdh-sha2-nistp256,ecdh-sha2-nistp384,ecdh-sha2-nistp521,diffie-hellman-group-exchange-sha256,diffie-hellman-group16-sha512,diffie-hellman-group18-sha512
MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com,hmac-sha2-512,hmac-sha2-256
ClientAliveInterval 15
ClientAliveCountMax 3
DisableForwarding yes
GSSAPIAuthentication no
HostbasedAuthentication no
IgnoreRhosts yes
LoginGraceTime 60
LogLevel VERBOSE
MaxAuthTries 4
MaxSessions 8
MaxStartups 10:30:60
PermitEmptyPasswords no
PermitRootLogin no
PermitUserEnvironment no
UsePAM yes
# END CIS
EOF
	cat /etc/ssh/sshd_config
} | put 0600 /etc/ssh/sshd_config.cis
mv /etc/ssh/sshd_config.cis /etc/ssh/sshd_config
mkdir -p /etc/ssh/sshd_config.d
chown root:root /etc/ssh/sshd_config.d; chmod 0700 /etc/ssh/sshd_config.d
find /etc/ssh/sshd_config.d -type f -exec chmod 0600 {} +
find /etc/ssh -name 'ssh_host_*_key' -exec chown root:root {} + -exec chmod 0600 {} +
find /etc/ssh -name 'ssh_host_*_key.pub' -exec chown root:root {} + -exec chmod 0644 {} +
mkdir -p /run/sshd
sshd -t

### 5.2 Privilege escalation
put 0440 /etc/sudoers.d/60-cis <<'EOF'
# CIS 5.2.2, 5.2.3, 5.2.6
Defaults use_pty
Defaults logfile="/var/log/sudo.log"
Defaults timestamp_timeout=15
EOF
visudo -cq
getent group "$SU_GROUP" >/dev/null || groupadd --system "$SU_GROUP"
grep -q "pam_wheel.so use_uid group=$SU_GROUP" /etc/pam.d/su || # 5.2.7
	sed -ri "/^auth\s+sufficient\s+pam_rootok\.so/a auth required pam_wheel.so use_uid group=$SU_GROUP" /etc/pam.d/su
grep -q "^auth required pam_wheel.so use_uid group=$SU_GROUP" /etc/pam.d/su

### 5.3 PAM
# Debian's own "unix" profile allows empty passwords (nullok). Divert it, so
# that package updates cannot bring it back.
if [ -z "$(dpkg-divert --list /usr/share/pam-configs/unix)" ]; then
	mkdir -p /usr/share/cis
	dpkg-divert --local --rename --divert /usr/share/cis/pam-config-unix.distrib \
		--add /usr/share/pam-configs/unix
fi
put 0644 /usr/share/pam-configs/unix <<'EOF'
Name: Unix authentication
Default: yes
Priority: 256
Auth-Type: Primary
Auth:
	[success=end default=ignore]	pam_unix.so try_first_pass
Auth-Initial:
	[success=end default=ignore]	pam_unix.so
Account-Type: Primary
Account:
	[success=end new_authtok_reqd=done default=ignore]	pam_unix.so
Account-Initial:
	[success=end new_authtok_reqd=done default=ignore]	pam_unix.so
Session-Type: Additional
Session:
	required	pam_unix.so
Session-Initial:
	required	pam_unix.so
Password-Type: Primary
Password:
	[success=end default=ignore]	pam_unix.so obscure use_authtok try_first_pass yescrypt
Password-Initial:
	[success=end default=ignore]	pam_unix.so obscure yescrypt
EOF
put 0644 /usr/share/pam-configs/faillock <<'EOF'
Name: Enable pam_faillock to deny access
Default: yes
Priority: 0
Auth-Type: Primary
Auth:
	[default=die]	pam_faillock.so authfail
EOF
put 0644 /usr/share/pam-configs/faillock_notify <<'EOF'
Name: Notify of failed login attempts and reset count upon success
Default: yes
Priority: 1024
Auth-Type: Primary
Auth:
	requisite	pam_faillock.so preauth
Account-Type: Primary
Account:
	required	pam_faillock.so
EOF
# Priority between pwquality (1024) and unix (256): it reuses the checked password.
put 0644 /usr/share/pam-configs/pwhistory <<'EOF'
Name: pwhistory password history checking
Default: yes
Priority: 512
Password-Type: Primary
Password:
	requisite	pam_pwhistory.so remember=24 enforce_for_root try_first_pass use_authtok
EOF
pam-auth-update --package --force --enable unix faillock faillock_notify pwquality pwhistory
put 0644 /etc/security/faillock.conf <<'EOF'
# CIS 5.3.3.1.1, 5.3.3.1.2
deny = 5
unlock_time = 900
EOF
put 0644 /etc/security/pwquality.conf.d/60-cis.conf <<'EOF'
# CIS 5.3.3.2.x
difok = 2
minlen = 14
minclass = 3
maxrepeat = 3
maxsequence = 3
dictcheck = 1
enforcing = 1
enforce_for_root
EOF

### 5.4 Accounts
set_login_def() {
	if grep -Eq "^\s*$1\s" /etc/login.defs; then
		sed -ri "s/^\s*$1\s.*/$1 $2/" /etc/login.defs
	else
		echo "$1 $2" >> /etc/login.defs
	fi
}
set_login_def PASS_MAX_DAYS 365
set_login_def PASS_WARN_AGE 7
set_login_def ENCRYPT_METHOD YESCRYPT
set_login_def UMASK 027
useradd -D -f 45 >/dev/null
while IFS=: read -r name hash _; do
	case "$hash" in '$'*) chage --maxdays 365 --warndays 7 --inactive 45 "$name" ;; esac
done < /etc/shadow
if [ "$MODE" = --installer ]; then # the admin user created during installation
	while IFS=: read -r name _ uid _; do
		if [ "$uid" -ge 1000 ] && [ "$uid" -lt 60000 ]; then usermod -aG "$SSH_GROUP" "$name"; fi
	done < /etc/passwd
fi
put 0644 /etc/profile.d/50-cis-umask.sh <<'EOF'
# CIS 5.4.3.3
umask 027
EOF
put 0644 /etc/profile.d/50-cis-tmout.sh <<'EOF'
# CIS 5.4.3.2: idle shells are closed after 15 minutes
if (unset TMOUT) 2>/dev/null; then
	TMOUT=900
	readonly TMOUT
	export TMOUT
fi
EOF

### 6.1 Logging
put 0644 /etc/systemd/journald.conf.d/60-cis.conf <<'EOF'
# CIS 6.1.1.1.x
[Journal]
Storage=persistent
Compress=yes
ForwardToSyslog=yes
SystemMaxUse=500M
SystemKeepFree=200M
RuntimeMaxUse=100M
RuntimeKeepFree=50M
MaxFileSec=1month
EOF
systemctl mask systemd-journal-remote.socket systemd-journal-remote.service
# shellcheck disable=SC2016
grep -qs '^\$FileCreateMode 0640' /etc/rsyslog.conf /etc/rsyslog.d/*.conf ||
	printf '# CIS 6.1.2.3\n$FileCreateMode 0640\n' | put 0644 /etc/rsyslog.d/00-cis.conf
systemctl enable rsyslog.service
sed -ri 's/^(\s*create\s+)0?6[0-7][1-7]\b/\10640/' /etc/logrotate.d/* 2>/dev/null || true
log_permissions

### 6.3 File integrity: database is built on first boot, checked daily
systemctl enable dailyaidecheck.timer

### Level 2 additions
if [ "$LEVEL" = 2 ]; then

# 1.3.1.3 Every loaded AppArmor profile is enforcing. Debian ships many profiles in
# "unconfined" mode. They hold no restrictions, only a name, and enforcing them would block
# the program completely, so they are switched off instead. Profiles in complain mode do
# have real rules and are set to enforce.
mkdir -p /etc/apparmor.d/disable
for f in /etc/apparmor.d/*; do
	[ -f "$f" ] || continue
	if grep -Eq '^[^#]*flags=\([^)]*\bunconfined\b' "$f"; then
		ln -sf "$f" "/etc/apparmor.d/disable/$(basename "$f")"
	elif grep -Eq '^[^#]*flags=\([^)]*\bcomplain\b' "$f"; then
		sed -ri '/^[^#]*flags=\(/ { s/\bcomplain\b[, ]*//g; s/[, ]+\)/)/; s/ *flags=\(\)// }' "$f"
	fi
done
if [ "$MODE" != --installer ]; then
	for f in /etc/apparmor.d/disable/*; do
		if [ -e "$f" ]; then apparmor_parser -R "$f" 2>/dev/null || true; fi
	done
	systemctl reload apparmor.service
fi

# 5.2.4 Escalation always asks for a password
if grep -rEsn '^[^#]*NOPASSWD' /etc/sudoers /etc/sudoers.d; then
	say "WARNING: remove NOPASSWD from the lines above (5.2.4)"
fi

# 5.3.3.1.3 Lockout also covers root
cat >> /etc/security/faillock.conf <<'EOF'
# CIS 5.3.3.1.3
even_deny_root
root_unlock_time = 900
EOF

# 5.4.1.2, 5.4.3.1
set_login_def PASS_MIN_DAYS 1
while IFS=: read -r name hash _; do
	case "$hash" in '$'*) chage --mindays 1 "$name" ;; esac
done < /etc/shadow
sed -i '\|/nologin$|d' /etc/shells

# 6.2.1.3, 6.2.1.4 Auditing from the first process on
# shellcheck disable=SC2016
printf '%s\n' '# CIS 6.2.1.3, 6.2.1.4' \
	'GRUB_CMDLINE_LINUX="$GRUB_CMDLINE_LINUX audit=1 audit_backlog_limit=8192"' |
	put 0644 /etc/default/grub.d/60-cis-audit.cfg

# 6.2.2 Audit log storage. Logs are never deleted, and the server halts when the space
# is gone. The warning comes at 25 percent free, the halt at 5 percent. "email" also writes
# an alert to the system log, so it is useful without a mail server. "exec" would not do:
# auditd stops logging when it starts a script.
set_auditd() {
	if grep -Eq "^\s*$1\s*=" /etc/audit/auditd.conf; then
		sed -ri "s|^\s*$1\s*=.*|$1 = $2|" /etc/audit/auditd.conf
	else
		echo "$1 = $2" >> /etc/audit/auditd.conf
	fi
}
set_auditd max_log_file 50
set_auditd max_log_file_action keep_logs
set_auditd space_left 25%
set_auditd space_left_action email
set_auditd action_mail_acct root
set_auditd admin_space_left 5%
set_auditd admin_space_left_action halt
set_auditd disk_full_action halt
set_auditd disk_error_action syslog

# 6.2.3 Audit rules
echo '-c' | put 0640 /etc/audit/rules.d/01-cis-continue.rules
{
	W='-F perm=wa'; U='-F auid>=1000 -F auid!=unset'
	path() { printf -- '-a always,exit -F arch=b64 -S all -F path=%s %s -k %s\n' "$2" "$W" "$1"; }
	dir() { printf -- '-a always,exit -F arch=b64 -S all -F dir=%s %s -k %s\n' "$2" "$W" "$1"; }
	prog() { printf -- '-a always,exit -F arch=b64 -S all -F path=%s -F perm=x %s -k %s\n' "$2" "$U" "$1"; }
	calls() { # calls KEY SYSCALLS [FILTER] : for 32 and 64 bit programs
		local a
		for a in b32 b64; do
			printf -- '-a always,exit -F arch=%s -S %s%s -k %s\n' "$a" "$2" "${3:+ $3}" "$1"
		done
	}
	echo '# CIS 6.2.3.x. Written by cis-harden, put your own rules in another file.'
	path scope /etc/sudoers
	dir scope /etc/sudoers.d
	echo '-a always,exit -F arch=b64 -C euid!=uid -F auid!=unset -S execve -k user_emulation'
	path sudo_log_file /var/log/sudo.log
	echo '-a always,exit -F arch=b64 -S adjtimex,settimeofday -k time-change'
	echo '-a always,exit -F arch=b64 -S clock_settime -F a0=0x0 -k time-change'
	path localtime-change /etc/localtime
	calls system-locale sethostname,setdomainname
	for f in /etc/issue /etc/issue.net /etc/hosts /etc/hostname /etc/network/interfaces; do
		if [ -e "$f" ]; then path system-locale "$f"; fi
	done
	for f in /etc/network/interfaces.d /etc/netplan /etc/NetworkManager; do
		if [ -d "$f" ]; then dir system-locale "$f"; fi
	done
	find / \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /tmp \
		-o -path /media -o -path /mnt -o -path /cdrom \) -prune -o -type f -perm /6000 -print |
		sort | while IFS= read -r f; do
			printf -- '-a always,exit -F path=%s -F perm=x %s -k privileged\n' "$f" "$U"
		done
	calls access creat,open,openat,truncate,ftruncate "-F exit=-EACCES $U"
	calls access creat,open,openat,truncate,ftruncate "-F exit=-EPERM $U"
	for f in /etc/group /etc/passwd /etc/gshadow /etc/shadow /etc/security/opasswd \
		/etc/nsswitch.conf /etc/pam.conf; do path identity "$f"; done
	dir identity /etc/pam.d
	calls perm_mod chmod,fchmod,fchmodat,fchmodat2 "$U"
	calls perm_mod chown,fchown,lchown,fchownat "$U"
	calls perm_mod setxattr,lsetxattr,fsetxattr,removexattr,lremovexattr,fremovexattr "$U"
	calls mounts mount "$U"
	for f in /var/run/utmp /var/log/wtmp /var/log/btmp; do path session "$f"; done
	for f in /var/log/lastlog /var/run/faillock; do path logins "$f"; done
	calls delete unlink,unlinkat "$U"
	calls delete rename,renameat,renameat2 "$U"
	path MAC-policy /etc/apparmor
	dir MAC-policy /etc/apparmor.d
	for f in chcon setfacl chacl; do prog perm_chng "/usr/bin/$f"; done
	prog usermod /usr/sbin/usermod
	prog kernel_modules /usr/bin/kmod
	calls kernel_modules init_module,finit_module "$U"
	calls kernel_modules delete_module "$U"
} | put 0640 /etc/audit/rules.d/60-cis.rules
echo '-e 2' | put 0640 /etc/audit/rules.d/99-cis-immutable.rules
augenrules # the running rules are locked, so changes take effect at the next boot
systemctl enable audit-rules.service auditd.service

# 6.2.4 Audit file access
chown root:adm /var/log/audit; chmod 0750 /var/log/audit
find /etc/audit -type f \( -name '*.conf' -o -name '*.rules' \) -exec chown root:root {} + -exec chmod u-x,g-wx,o-rwx {} +
for f in auditctl auditd ausearch aureport augenrules; do
	chown root:root "/usr/sbin/$f"; chmod go-w "/usr/sbin/$f"
done

# 6.3.3 AIDE watches the audit tools
if ! grep -q '^/usr/sbin/auditctl ' /etc/aide/aide.conf; then
	{
		echo '# BEGIN CIS 6.3.3'
		for f in auditctl auditd ausearch aureport augenrules; do
			echo "/usr/sbin/$f p+i+n+u+g+s+b+acl+xattrs+sha512"
		done
		echo '# END CIS 6.3.3'
	} > /etc/aide/cis-block
	# The first match wins in AIDE, so the lines go before the included rules.
	awk 'NR==FNR { b = b $0 "\n"; next } /^@@x_include / && !d { printf "%s", b; d=1 } { print }' \
		/etc/aide/cis-block /etc/aide/aide.conf > /etc/aide/aide.conf.cis
	cat /etc/aide/aide.conf.cis > /etc/aide/aide.conf
	rm -f /etc/aide/aide.conf.cis
	grep -q '^/usr/sbin/auditctl ' /etc/aide/aide.conf
	rm -f /etc/aide/cis-block
fi

fi # end of Level 2 additions

### 7.1 System file permissions
chown root:root /etc/passwd /etc/passwd- /etc/group /etc/group- /etc/shells 2>/dev/null || true
chmod u-x,go-wx /etc/passwd /etc/passwd- /etc/group /etc/group- /etc/shells 2>/dev/null || true
for f in /etc/shadow /etc/shadow- /etc/gshadow /etc/gshadow-; do
	[ -e "$f" ] || continue
	chown root:shadow "$f"; chmod u-x,g-wx,o-rwx "$f"
done
for f in /etc/security/opasswd /etc/security/opasswd.old; do
	[ -e "$f" ] || continue
	chown root:root "$f"; chmod 0600 "$f"
done

### 1.4 Boot loader password. Normal start-up stays free of prompts.
if [ -s /root/.cis-grub-password ]; then
	pw=$(cat /root/.cis-grub-password)
	hash=$(printf '%s\n%s\n' "$pw" "$pw" | grub-mkpasswd-pbkdf2 | grep -o 'grub\.pbkdf2\.sha512\..*')
	unset pw
	rm -f /root/.cis-grub-password
	put 0700 /etc/grub.d/01_cis_password <<EOF
#!/bin/sh
cat <<'GRUB'
set superusers="root"
password_pbkdf2 root $hash
GRUB
EOF
elif [ "$MODE" = --installer ]; then
	say "no boot loader password was provided (1.4.1)"
	exit 1
fi
grep -q -- '--unrestricted' /etc/grub.d/10_linux ||
	sed -ri 's/^(CLASS="[^"]*)"/\1 --unrestricted"/' /etc/grub.d/10_linux
grep -q -- '--unrestricted' /etc/grub.d/10_linux
update-initramfs -u -k all
update-grub
chown root:root /boot/grub/grub.cfg; chmod 0600 /boot/grub/grub.cfg
grep -q '^password_pbkdf2' /boot/grub/grub.cfg

if [ "$MODE" = --installer ]; then systemctl enable cis-firstboot.service; fi
say "done"
