#!/bin/bash
# Builds the CIS Level 1 or Level 2 Server installer ISO from the official Debian netinst image.
# Needs: xorriso curl gpg gpgv apt-utils jigdo-file, and the debian-archive-keyring and
# debian-keyring packages. Runs on Debian or Ubuntu, amd64, without root.
set -euo pipefail
trap 'echo "build.sh failed at line $LINENO" >&2' ERR
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=config.env
. "$HERE/config.env"
LISTS=("$HERE/packages.txt")
AUDIT_SIZE='500 1000 5000' # minimum, priority and maximum in MB for /var/log/audit
case $CIS_LEVEL in
	1) ;;
	2) LISTS+=("$HERE/packages-level2.txt"); AUDIT_SIZE='2000 4000 20000' ;; # logs are never deleted (6.2.2.2)
	*) echo "CIS_LEVEL must be 1 or 2" >&2; exit 1 ;;
esac
TITLE="CIS Level $CIS_LEVEL Server" VOLID=DEBIAN13_CIS_L$CIS_LEVEL
case $KERNEL in
	stable) ;;
	backports) LISTS+=("$HERE/packages-backports.txt"); TITLE="$TITLE, backports kernel" VOLID=${VOLID}_BPO ;;
	*) echo "KERNEL must be stable or backports" >&2; exit 1 ;;
esac
WORK=${WORK:-$HERE/work}
OUTDIR=${OUTDIR:-$HERE/out}
MIRROR=https://deb.debian.org/debian
SNAPSHOT=https://snapshot.debian.org/archive/debian/$SNAPSHOT_DATE
ISO=debian-$DEBIAN_VERSION-amd64-netinst.iso
CDURL=https://cdimage.debian.org/cdimage
mkdir -p "$WORK" "$OUTDIR"

step() { echo "== $*"; }

step "Download and verify $ISO"
fetch_from() {
	curl -fsSL --retry 3 -o "$WORK/SHA512SUMS" "$1/SHA512SUMS" &&
	curl -fsSL --retry 3 -o "$WORK/SHA512SUMS.sign" "$1/SHA512SUMS.sign"
}
# The current release lives under release/, older ones move to archive/.
BASE=$CDURL/release/$DEBIAN_VERSION/amd64/iso-cd
fetch_from "$BASE" || { BASE=$CDURL/archive/$DEBIAN_VERSION/amd64/iso-cd; fetch_from "$BASE"; }
gpgv --keyring /usr/share/keyrings/debian-role-keys.gpg "$WORK/SHA512SUMS.sign" "$WORK/SHA512SUMS"
get_part() { # one file of the image, from the mirror or, if replaced there, the archive
	local rel=$1
	[ -f "$rel" ] && return
	mkdir -p "$(dirname "$rel")"
	curl -fsSL --retry 3 -o "$rel.tmp" "$MIRROR/$rel" ||
		curl -fsSL --retry 3 -o "$rel.tmp" "$SNAPSHOT/$rel" || { echo "missing: $rel" >&2; return 1; }
	mv "$rel.tmp" "$rel"
}
from_jigdo() { # Debian's own method to rebuild the identical ISO from its packages
	local j=${BASE%/iso-cd}/jigdo-cd/${ISO%.iso} d=$WORK/jigdo
	mkdir -p "$d/parts"
	curl -fsSL --retry 3 -o "$d/n.jigdo" "$j.jigdo"
	curl -fsSL --retry 3 -o "$d/n.template" "$j.template"
	export -f get_part; export MIRROR SNAPSHOT
	(cd "$d/parts" && zcat -f ../n.jigdo | sed -n 's/^[^#]*=Debian:\([^ ]*\).*/\1/p' |
		xargs -P 8 -I{} bash -c 'get_part "$1"' _ {})
	jigdo-file make-image --report=quiet --force --cache="$d/cache" --image="$WORK/$ISO" \
		--jigdo="$d/n.jigdo" --template="$d/n.template" "$d/parts//"
}
if [ ! -f "$WORK/$ISO" ]; then
	if curl -fL --retry 3 -o "$WORK/$ISO.part" "$BASE/$ISO"; then
		mv "$WORK/$ISO.part" "$WORK/$ISO"
	else
		echo "Direct download failed, rebuilding the image with jigdo"
		from_jigdo
	fi
fi
(cd "$WORK" && grep " $ISO\$" SHA512SUMS | sha512sum -c -)

step "Extract"
rm -rf "$WORK/new" "$WORK/apt"
mkdir -p "$WORK/new" "$WORK/apt"
IDX=dists/trixie/main/binary-amd64/Packages
xorriso -osirrox on -indev "$WORK/$ISO" \
	-extract /dists "$WORK/new/dists" -extract /md5sum.txt "$WORK/new/md5sum.txt" 2>/dev/null
chmod -R u+w "$WORK/new"
[ -f "$WORK/new/$IDX" ] || gunzip -k "$WORK/new/$IDX.gz"

step "Resolve packages"
A=$WORK/apt
mkdir -p "$A"/{etc/apt.conf.d,etc/preferences.d,state/lists/partial,cache/archives/partial}
: > "$A/status"
echo "deb [arch=amd64 signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] $MIRROR trixie main" > "$A/etc/sources.list"
if [ "$KERNEL" = backports ]; then
	sed 's/ trixie main$/ trixie-backports main/' "$A/etc/sources.list" > "$A/bpo"
	cat "$A/bpo" >> "$A/etc/sources.list"
	# Only the kernel's own packages come from backports, the rest stays stable.
	cat > "$A/etc/preferences" <<-EOF
		Package: src:linux:any src:linux-signed-amd64:any src:linux-base:any
		Pin: release n=trixie-backports
		Pin-Priority: 600
	EOF
fi
cat > "$A/apt.conf" <<EOF
Dir::Etc "$A/etc";
Dir::Etc::Parts "$A/etc/apt.conf.d";
Dir::State "$A/state";
Dir::State::status "$A/status";
Dir::Cache "$A/cache";
APT::Architecture "amd64";
APT::Architectures { "amd64"; };
APT::Install-Recommends "false";
APT::Sandbox::User "";
Acquire::Languages "none";
EOF
export APT_CONFIG=$A/apt.conf
apt-get update
mapfile -t PKGS < <(grep -hEv '^\s*(#|$)' "${LISTS[@]}"; tr ' ' '\n' <<< "$EXTRA_PACKAGES" | sed '/^$/d')
# With an empty dpkg status this lists the full dependency tree.
apt-get -y --print-uris install "${PKGS[@]}" | sed -n "s/^'\([^']*\)' .*/\1/p" > "$WORK/uris"
[ -s "$WORK/uris" ]
rm -f "$WORK/extra.packages"
while read -r uri; do
	rel=${uri#"$MIRROR/"}
	rel=${rel//%2b/+}; rel=${rel//%7e/"~"}; rel=${rel//%3a/:}
	grep -qxF "Filename: $rel" "$WORK/new/$IDX" && continue
	mkdir -p "$WORK/debs/$(dirname "$rel")"
	[ -f "$WORK/debs/$rel" ] || curl -fsSL --retry 3 -o "$WORK/debs/$rel" "$uri"
	name=$(dpkg-deb -f "$WORK/debs/$rel" Package)
	apt-cache show --no-all-versions "$name" > "$WORK/stanza"
	grep -qxF "Filename: $rel" "$WORK/stanza"
	echo "$(sed -n 's/^SHA256: //p' "$WORK/stanza")  $WORK/debs/$rel" | sha256sum -c --quiet -
	mkdir -p "$WORK/new/$(dirname "$rel")"
	cp "$WORK/debs/$rel" "$WORK/new/$rel"
	{ cat "$WORK/stanza"; echo; } >> "$WORK/extra.packages"
	echo "added $(basename "$rel")"
done < "$WORK/uris"
unset APT_CONFIG

step "Update the package index on the disc"
DROP=()
if [ "$KERNEL" = backports ]; then
	# Leave the stable kernel off the disc, so that only the newer one can be installed.
	awk -v RS= -v ORS='\n\n' '/^Package: linux-image-/ { print }' "$WORK/new/$IDX" |
		sed -n 's/^Filename: //p' > "$WORK/drop"
	[ -s "$WORK/drop" ]
	awk -v RS= -v ORS='\n\n' '!/^Package: linux-image-/ { print }' "$WORK/new/$IDX" > "$WORK/kept"
	mv "$WORK/kept" "$WORK/new/$IDX"
	while read -r f; do DROP+=(-rm "/$f" --); done < "$WORK/drop"
	(cd "$WORK/new" && grep -vFf "$WORK/drop" md5sum.txt > "$WORK/md5.kept" && mv "$WORK/md5.kept" md5sum.txt)
fi
if [ -f "$WORK/extra.packages" ]; then
	{ echo; sed '/^$/N;/^\n$/D' "$WORK/extra.packages"; } >> "$WORK/new/$IDX"
fi
gzip -9nc "$WORK/new/$IDX" > "$WORK/new/$IDX.gz"
rm -f "$WORK/new/$IDX"
REL=$WORK/new/dists/trixie/Release
sed -n '/^\(MD5Sum\|SHA\)/q;p' "$REL" > "$WORK/Release.head"
apt-ftparchive release "$WORK/new/dists/trixie" | sed -n '/^\(MD5Sum\|SHA\)/,$p' > "$WORK/Release.sums"
cat "$WORK/Release.head" "$WORK/Release.sums" > "$REL"
rm -f "$WORK/new/dists/trixie/InRelease" "$WORK/new/dists/trixie/Release.gpg"

step "Add preseed, hardening files and boot menus"
sed "s|@PACKAGES@|${PKGS[*]}|; s|@AUDIT_SIZE@|$AUDIT_SIZE|" "$HERE/files/preseed.cfg" > "$WORK/new/preseed.cfg"
cp -r "$HERE/files/cis" "$WORK/new/cis"
echo "$CIS_LEVEL" > "$WORK/new/cis/level"
[ "$KERNEL" != backports ] || cp "$HERE/files/debian-backports.sources" "$WORK/new/cis/"
ARGS='auto=true file=/cdrom/preseed.cfg locale=en_US.UTF-8 keymap=us'
mkdir -p "$WORK/new/isolinux" "$WORK/new/boot/grub"
cat > "$WORK/new/isolinux/isolinux.cfg" <<EOF
default vesamenu.c32
prompt 0
timeout 0
menu title Debian $DEBIAN_VERSION - $TITLE
label cis
	menu label ^Install Debian with CIS Level $CIS_LEVEL Server hardening
	menu default
	kernel /install.amd/vmlinuz
	append initrd=/install.amd/initrd.gz vga=788 $ARGS --- quiet
label rescue
	menu label ^Rescue mode
	kernel /install.amd/vmlinuz
	append initrd=/install.amd/initrd.gz vga=788 rescue/enable=true --- quiet
EOF
cat > "$WORK/new/boot/grub/grub.cfg" <<EOF
set timeout=-1
set default=0
if loadfont \$prefix/font.pf2 ; then
	set gfxmode=800x600
	set gfxpayload=keep
	insmod efi_gop
	insmod efi_uga
	insmod video_bochs
	insmod video_cirrus
	insmod gfxterm
	insmod png
	terminal_output gfxterm
fi
menuentry 'Install Debian with CIS Level $CIS_LEVEL Server hardening' {
	linux /install.amd/vmlinuz vga=788 $ARGS --- quiet
	initrd /install.amd/initrd.gz
}
menuentry 'Rescue mode' {
	linux /install.amd/vmlinuz vga=788 rescue/enable=true --- quiet
	initrd /install.amd/initrd.gz
}
EOF

step "Refresh md5sum.txt"
(
	cd "$WORK/new"
	find . -type f ! -name md5sum.txt ! -path './isolinux/*' -print0 | sort -z | xargs -0 md5sum > "$WORK/md5.new"
	awk 'NR==FNR { n[$2]=1; next } !($2 in n)' "$WORK/md5.new" md5sum.txt > "$WORK/md5.old"
	cat "$WORK/md5.old" "$WORK/md5.new" > md5sum.txt
)

step "Write the ISO"
rm -f "$OUTDIR/$OUTPUT"
# Keeps Debian's signed boot files and boot layout exactly as they are.
xorriso -indev "$WORK/$ISO" -outdev "$OUTDIR/$OUTPUT" \
	-boot_image any replay -volid "$VOLID" \
	-rm_r /dists -- "${DROP[@]}" \
	-chown_r 0 / -- -map "$WORK/new" / 
(cd "$OUTDIR" && sha256sum "$OUTPUT" > "$OUTPUT.sha256")
ls -l "$OUTDIR"
