#!/bin/sh -eux

# register function for reliable cleanup when script exits (both regular exit
# and premature termination due to errors, signals, etc.)
cleanup()
{
	# unmount ESP
	if mountpoint -q image_uefi.mnt ; then
		umount image_uefi.mnt
	fi

	# detach image loop device
	if [ -b "${DEV:-}" ] ; then
		losetup -d ${DEV}
	fi

	# delete mountpoint directory
	if [ -d image_uefi.mnt ] ; then
		rmdir image_uefi.mnt
	fi
}
trap "cleanup" EXIT INT

# delete old artifacts
rm -f rootfs.squashfs rootfs-*.squashfs debian-live.efi debian-live-nocopy.efi image_uefi.bin

# get kernel version
KERNEL=$(readlink rootfs/vmlinuz)
KERNEL_VERSION=${KERNEL#boot/vmlinuz-}

# create compressed rootfs image, named after its SHA-256 checksum. the
# checksum is passed to the initramfs via kernel command line, which searches
# all FAT file systems for the image (see rootfs-overlay.deb.d/)
mksquashfs rootfs rootfs.squashfs -comp zstd -e boot -e initrd.img -e initrd.img.old -e vmlinuz -e vmlinuz.old
SHA256=$(sha256sum rootfs.squashfs | cut -d ' ' -f 1)
mv rootfs.squashfs rootfs-$SHA256.squashfs
CMDLINE="boot=rootfs-overlay rootfs-overlay-sha256=$SHA256"

# create unified kernel image (UKI) with two profiles (enumerated as separate
# entries by systemd-boot, profile 0 is the default when booted directly),
# using the stub of the live system and ukify of the build host (>= 257)
ukify build \
	--stub=rootfs/usr/lib/systemd/boot/efi/addonx64.efi.stub \
	--profile="$(printf 'ID=nocopy\nTITLE=load from boot medium')" \
	--cmdline="$CMDLINE rootfs-overlay-copy=0" \
	--output=debian-live-nocopy.efi
ukify build \
	--stub=rootfs/usr/lib/systemd/boot/efi/linuxx64.efi.stub \
	--linux=rootfs/boot/vmlinuz-$KERNEL_VERSION \
	--initrd=rootfs/boot/initrd.img-$KERNEL_VERSION \
	--uname=$KERNEL_VERSION \
	--os-release=@rootfs/usr/lib/os-release \
	--profile="$(printf 'ID=copy\nTITLE=copy to ramdisk, boot medium unpluggable')" \
	--cmdline="$CMDLINE rootfs-overlay-copy=1" \
	--join-profile=debian-live-nocopy.efi \
	--output=debian-live.efi
rm debian-live-nocopy.efi

# create sparse file for disk image that fits UKI + squashfs + 64 MiB
SIZE=$(($(stat -c %s debian-live.efi) + $(stat -c %s rootfs-$SHA256.squashfs)))
dd if=/dev/null of=image_uefi.bin bs=1M seek=$(($SIZE / 1024 / 1024 + 64))
# create MBR partition table with single EFI system parititon (ESP)
sfdisk image_uefi.bin <<-EOF
	label: mbr
	2048 + U *
EOF

# mount disk image as loop device and format with FAT32
DEV=$(losetup --find --show --partscan image_uefi.bin)
mkfs.vfat -F32 ${DEV}p1

# mount FAT32 partition
mkdir -p image_uefi.mnt
mount ${DEV}p1 image_uefi.mnt

# create systemd-boot configuration (UKI in /EFI/Linux/ is discovered
# automatically, including its profiles)
mkdir -p image_uefi.mnt/EFI/BOOT/ image_uefi.mnt/EFI/Linux/ image_uefi.mnt/loader/entries/ image_uefi.mnt/EFI/memtest86+/
if [ -e rootfs/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed ] ; then
	cp rootfs/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed image_uefi.mnt/EFI/BOOT/BOOTX64.EFI
else
	cp rootfs/usr/lib/systemd/boot/efi/systemd-bootx64.efi image_uefi.mnt/EFI/BOOT/BOOTX64.EFI
fi
cp memtest86plus/build/x86_64/mt86plus image_uefi.mnt/EFI/memtest86+/memtest86+.efi
cat >image_uefi.mnt/loader/loader.conf <<-EOF
	default  debian-live.efi
	timeout  3
EOF
cat >image_uefi.mnt/loader/entries/memtest.conf <<-EOF
	title   Memtest86+
	efi     /EFI/memtest86+/memtest86+.efi
EOF

# copy UKI and squashfs onto boot partition
cp debian-live.efi rootfs-$SHA256.squashfs image_uefi.mnt/EFI/Linux/

# cleanup() will be called by EXIT trap
