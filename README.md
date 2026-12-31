# Debian 13 server installer, CIS Level 2, Linux 7.3

Builds a bootable ISO from the official Debian 13.8 netinst image. The installer sets up
Debian to the CIS Debian Linux 13 Benchmark v1.1.0, Level 2 - Server, which includes
everything in Level 1. It installs the Linux 7.3 kernel from trixie-backports. The disc holds
every package it needs, so installation works without a network.

Read "What Level 2 changes" below before you install. Level 2 is meant for servers where
security matters more than convenience, and a server that runs out of audit log space shuts
itself down.

## Get the ISO

Download the ISO and its `.sha256` file from the
[latest release](https://github.com/richardjenniss/Debian_Server_Trixie_Kernel7.3_CIS_L2/releases/latest),
or build it yourself with the steps under "Build". Check the download before you use it. The
result must match the `.sha256` file.

Windows (Command Prompt):

    certutil -hashfile debian-13.8.0-amd64-cis-l2-server-backports-kernel.iso SHA256

Linux:

    sha256sum -c debian-13.8.0-amd64-cis-l2-server-backports-kernel.iso.sha256

The ISO is for amd64 and about 800 MB, so it needs a DVD or USB stick; it does not fit on a
700 MB CD.

## Install

1. Write the ISO to a DVD or USB stick, or attach it to a virtual machine (20 GB
   disk or larger, amd64, BIOS or UEFI).
2. Choose "Install Debian with CIS Level 2 Server hardening".
3. Answer the questions: hostname, admin user and password, boot loader password,
   and the confirmation before the disk is erased.

Use an admin password of at least 14 characters with three character types. The
installer itself does not enforce this, but the installed system does at the next
password change. The name "admin" is reserved by Debian.

## After installation

- Log in as the admin user and use `sudo`. The root account is locked.
- SSH is open and limited to the group `sshusers`. The admin user is a member. Add others
  with `sudo usermod -aG sshusers NAME`.
- `su` is blocked for everyone until you add users to the group `sugroup`.
- The boot loader user is `root`, with the password you chose. It is only needed to edit
  boot entries. Because root is locked, single-user and emergency mode cannot be used; boot
  the disc in rescue mode instead.
- The first boot builds the AIDE file integrity database in the background.
- To apply the settings again later, for example after a big upgrade: `sudo cis-harden`.
- If the server had no internet access during installation, run
  `sudo apt update && sudo apt full-upgrade` once it does.

## Backports kernel

The kernel does not come from the stable release of Debian 13:

- It installs `linux-image-amd64` and `linux-headers-amd64` from trixie-backports, version
  7.3.8 when this was written. A build takes the newest version available there at that time.
  Debian's own 6.12 kernel is not installed. The headers bring Debian's C compiler packages
  with them.
- It adds `/etc/apt/sources.list.d/debian-backports.sources`, with `https` because the
  benchmark requires it (1.2.1.11). `apt upgrade` then keeps the kernel current from
  backports. Other packages stay on stable unless you ask for a newer one with
  `sudo apt install -t trixie-backports NAME`.
- The installer itself still runs on 6.12, so very new hardware that needs Linux 7 may not be
  seen during installation.

Backports are maintained separately from Debian's stable security updates, so kernel fixes may
arrive on a different schedule. Update regularly, and see https://backports.debian.org for the
support terms.

## If lvm2-monitor.service shows as failed

Debian starts this service and the `/run/lock` mount at the same moment, so now and then it
fails at start-up. It only watches LVM mirrors and snapshots, which this layout does not use,
so it does no harm. To stop it from happening:

    sudo mkdir -p /etc/systemd/system/lvm2-monitor.service.d
    printf '[Unit]\nAfter=run-lock.mount\n' | sudo tee /etc/systemd/system/lvm2-monitor.service.d/lock.conf

## What Level 2 changes

**Audit logs and shutdown (6.2.2).** The audit service records logins, use of sudo, changes to
accounts, file deletions and more. The benchmark requires that these logs are never deleted
and that the server stops when there is no room for them:

- At 25 percent free space on `/var/log/audit` an alert goes to the system log
  (`journalctl -t auditd`), and by mail to root if you install a mail server.
- At 5 percent free space the server powers off. It does so again at every start until there
  is room.
- So plan to copy old files (`audit.log.1` and up) elsewhere and remove them, and watch the
  free space. The volume gets 2 to 20 GB, depending on the disk. The installer uses the
  whole disk, so to enlarge it later add a disk (here `/dev/sdb`) and run
  `sudo vgextend vg0 /dev/sdb` and `sudo lvextend -r -L +5G /dev/vg0/var_log_audit`.

To get back in when the server keeps powering off: at the boot menu press `e`, enter user
`root` and the boot loader password, add ` systemd.mask=auditd.service` to the end of the
line that starts with `linux`, and press Ctrl-x. Log in, move old audit files away and
restart. Because of this, keep the boot loader password somewhere safe.

**Firewall (4.1.4).** Outgoing traffic is blocked too, except DNS (53), HTTP and HTTPS (80, 443),
time (123) and DHCP. Ping to IPv4 addresses does not work from the server. Allow more with, for
example, `sudo ufw allow out 587/tcp`.

**Audit rules are locked (6.2.3.35).** Changes to the rules need a restart. Put your own rules in
a separate file in `/etc/audit/rules.d/`, with a name before `99-`. After installing software
that brings new SUID programs, run `sudo cis-harden` and restart, so that these are audited too.

**Other differences:**

- The kernel modules overlay, squashfs and udf are blocked (1.1.1.6 - 1.1.1.8). Docker, Podman
  and snap need overlay or squashfs and will not work as usual.
- A new password can be changed again only after one day (5.4.1.2). This also applies to the
  password you choose during installation.
- Five wrong passwords also lock root for 15 minutes (5.3.3.1.3).
- AppArmor profiles that Debian ships in complain mode are enforced. The profiles in
  "unconfined" mode, which hold no restrictions and cover programs such as browsers, are
  switched off, because enforcing them would block those programs completely (1.3.1.3).
- Suggested and recommended packages are not installed automatically (1.2.1.2).

## Build

On Debian or Ubuntu (amd64), no root needed for the build itself:

    sudo apt install xorriso curl gpg gpgv apt-utils jigdo-file \
        debian-archive-keyring debian-keyring
    ./build.sh                       # Linux 7.3 from trixie-backports
    KERNEL=stable ./build.sh         # Debian 13's own Linux 6.12

The result is in `out/`, with its SHA-256 beside it. The script checks Debian's signature on the original image.

The build files are shared with the Level 1 installer, so they also contain its settings.
`config.env` selects Level 2 here.

| File | Purpose |
| --- | --- |
| `config.env` | Debian version, level, kernel, file name, extra packages |
| `packages.txt`, `packages-level2.txt`, `packages-backports.txt` | Packages the hardening needs |
| `files/preseed.cfg` | Installer answers and disk layout |
| `files/debian-backports.sources` | The backports package source |
| `files/cis/harden.sh` | The CIS settings, with control numbers |

Language is US English, US keyboard, and the clock is UTC. Change these in
`files/preseed.cfg` and in the `ARGS` line of `build.sh`.

## What still needs your decision

These controls cannot be settled by an installer, or are deliberate exceptions.

| Control | Status |
| --- | --- |
| 1.1.1.11, 3.2.7 Unused file system and network modules | Manual. Only the modules the benchmark names are blocked. Review the rest for your site. |
| 1.2.2.1 Updates | Installed during setup only if the server can reach deb.debian.org. |
| 2.1.23 Listening services | Manual. A new install listens on SSH only; chrony is local, plus the DHCP client. |
| 2.3.3.1 Time servers | Uses Debian's public pool. Put your own in `/etc/chrony/sources.d/` if policy says so. |
| 3.1.1 IPv6 | Left enabled, with router advertisements refused as required. IPv6 addresses therefore need DHCPv6 or manual set-up. |
| 6.1.1.1.4, 6.1.1.1.5, 6.1.2.4, 6.1.2.7 Log access, rules and rotation | Debian defaults plus size limits. Compare with your site policy. |
| 6.1.2.5 Remote log host | Not configured. Needs the address of your log server. |
| 6.1.2.9, 6.1.2.10 Encrypted log forwarding | Not configured, for the same reason. The needed package is installed; see the example below. |
| 4.1.4 Outgoing firewall | Manual. Blocked by default with the exceptions listed above. Compare with your site policy. |
| 6.2.2.4 Low space warning | Set to `email`. Mail is only sent once you install and configure a mail server; until then the alert is in the system log. |
| 7.1.5 - 7.1.8 Shadow files | Owned by `root:shadow`, mode 0640. The audit tool wants `root:root`, which would break Debian's password checking for normal users. |
| 7.1.13 SUID and SGID files | Manual review. |

Example for encrypted log forwarding, in `/etc/rsyslog.d/60-forward.conf`. Replace the
server name and add your certificate authority's file, then run
`sudo ufw allow out 6514/tcp` and `sudo systemctl restart rsyslog`:

    global(DefaultNetstreamDriverCAFile="/etc/ssl/certs/your-ca.pem")
    action(type="omfwd" target="logs.example.com" port="6514" protocol="tcp"
           StreamDriver="gtls" StreamDriverMode="1" StreamDriverAuthMode="x509/name"
           StreamDriverPermittedPeers="logs.example.com")

Side effects worth knowing: USB storage is disabled on the installed system (1.1.1.10),
idle shells close after 15 minutes (5.4.3.2), passwords expire after 365 days (5.4.1.1),
SSH forwarding is off (5.1.9), and five wrong passwords lock an account for 15 minutes
(5.3.3.1).

"CIS Level 2" here means the settings were written to match the benchmark and checked with
third-party audit tools. It is not a certification by CIS. For formal evidence, run CIS-CAT
or your own scanner on an installed server.
