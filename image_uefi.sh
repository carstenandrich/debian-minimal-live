#!/bin/sh -eux

# register function for reliable cleanup when script exits (both regular exit
# and premature termination due to errors, signals, etc.)
cleanup()
{
	# unmount ESP
	if mountpoint -q build/image_uefi.mnt ; then
		umount build/image_uefi.mnt
	fi

	# detach image loop device
	if [ -b "${DEV:-}" ] ; then
		losetup -d ${DEV}
	fi

	# delete mountpoint directory
	if [ -d build/image_uefi.mnt ] ; then
		rmdir build/image_uefi.mnt
	fi
}
trap "cleanup" EXIT INT

# delete old artifacts
rm -f build/rootfs.squashfs build/rootfs-*.squashfs build/debian-live.efi build/debian-live-nocopy.efi build/image_uefi.bin

# get kernel version
KERNEL=$(readlink build/rootfs/vmlinuz)
KERNEL_VERSION=${KERNEL#boot/vmlinuz-}

# create compressed rootfs image, named after its SHA-256 checksum. the
# checksum is passed to the initramfs via kernel command line, which searches
# all FAT file systems for the image (see rootfs-overlay.deb.d/)
mksquashfs build/rootfs build/rootfs.squashfs -comp zstd -e boot -e initrd.img -e initrd.img.old -e vmlinuz -e vmlinuz.old
SHA256=$(sha256sum build/rootfs.squashfs | cut -d ' ' -f 1)
mv build/rootfs.squashfs build/rootfs-$SHA256.squashfs
CMDLINE="boot=rootfs-overlay rootfs-overlay-sha256=$SHA256"

# create unified kernel image (UKI) with two profiles (enumerated as separate
# entries by systemd-boot, profile 0 is the default when booted directly),
# using the stub of the live system and ukify of the build host (>= 257)
ukify build \
	--stub=build/rootfs/usr/lib/systemd/boot/efi/addonx64.efi.stub \
	--profile="$(printf 'ID=nocopy\nTITLE=load from boot medium')" \
	--cmdline="$CMDLINE rootfs-overlay-copy=0" \
	--output=build/debian-live-nocopy.efi
ukify build \
	--stub=build/rootfs/usr/lib/systemd/boot/efi/linuxx64.efi.stub \
	--linux=build/rootfs/boot/vmlinuz-$KERNEL_VERSION \
	--initrd=build/rootfs/boot/initrd.img-$KERNEL_VERSION \
	--uname=$KERNEL_VERSION \
	--os-release=@build/rootfs/usr/lib/os-release \
	--profile="$(printf 'ID=copy\nTITLE=copy to ramdisk, boot medium unpluggable')" \
	--cmdline="$CMDLINE rootfs-overlay-copy=1" \
	--join-profile=build/debian-live-nocopy.efi \
	--output=build/debian-live.efi
rm build/debian-live-nocopy.efi

# create sparse file for disk image that fits UKI + squashfs + 64 MiB
SIZE=$(($(stat -c %s build/debian-live.efi) + $(stat -c %s build/rootfs-$SHA256.squashfs)))
dd if=/dev/null of=build/image_uefi.bin bs=1M seek=$(($SIZE / 1024 / 1024 + 64))
# create MBR partition table with single EFI system parititon (ESP)
sfdisk build/image_uefi.bin <<-EOF
	label: mbr
	2048 + U *
EOF

# mount disk image as loop device and format with FAT32
DEV=$(losetup --find --show --partscan build/image_uefi.bin)
mkfs.vfat -F32 ${DEV}p1

# mount FAT32 partition
mkdir -p build/image_uefi.mnt
mount ${DEV}p1 build/image_uefi.mnt

# create systemd-boot configuration (UKI in /EFI/Linux/ is discovered
# automatically, including its profiles)
mkdir -p build/image_uefi.mnt/EFI/BOOT/ build/image_uefi.mnt/EFI/Linux/ build/image_uefi.mnt/loader/entries/ build/image_uefi.mnt/EFI/memtest86+/
if [ -e build/rootfs/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed ] ; then
	cp build/rootfs/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed build/image_uefi.mnt/EFI/BOOT/BOOTX64.EFI
else
	cp build/rootfs/usr/lib/systemd/boot/efi/systemd-bootx64.efi build/image_uefi.mnt/EFI/BOOT/BOOTX64.EFI
fi
cp build/memtest86plus/build/x86_64/mt86plus build/image_uefi.mnt/EFI/memtest86+/memtest86+.efi
cat >build/image_uefi.mnt/loader/loader.conf <<-EOF
	default  debian-live.efi
	timeout  3
EOF
cat >build/image_uefi.mnt/loader/entries/memtest.conf <<-EOF
	title   Memtest86+
	efi     /EFI/memtest86+/memtest86+.efi
EOF

# copy UKI and squashfs onto boot partition
cp build/debian-live.efi build/rootfs-$SHA256.squashfs build/image_uefi.mnt/EFI/Linux/

# cleanup() will be called by EXIT trap
