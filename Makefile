# select Debian suite (supports trixie and sid; UKI profiles require systemd >= 257)
DEBIAN_SUITE=sid

SHELL=/bin/sh

# default target: build disk image
.PHONY: default
default: build/image_uefi.bin

# short aliases for build targets
.PHONY: bootstrap rootfs image_uefi.bin
bootstrap: build/bootstrap
rootfs: build/rootfs
image_uefi.bin: build/image_uefi.bin

# delete all build artifacts. build is a symlink to a directory in /tmp
.PHONY: clean
clean:
	@if [ -h build ] ; then \
		rm -rf --one-file-system "$$(readlink build)" ;\
		rm build ; \
	else \
		rm -rf --one-file-system build ; \
	fi

# build directory: symlink to a new directory in /tmp (ideally a tmpfs).
# readable by other users, e.g., for running QEMU as regular user.
# a dangling symlink (e.g., after reboot) is replaced.
build:
	rm -f build
	ln -s "$$(mktemp -d /tmp/debian-minimal-live-build.XXXXXXXX)" build
	chmod 755 "$$(readlink build)"

# dependency: build rootfs-overlay.deb from source files
build/rootfs-overlay.deb: rootfs-overlay.deb.d | build
	dpkg-deb -b rootfs-overlay.deb.d build/rootfs-overlay.deb

# dependency: build memtest86+ x86_64 efi binary. its Makefile does not support
# out-of-tree builds, so the submodule is copied into build/ and built there
build/memtest86plus/build/x86_64/mt86plus: memtest86plus | build
	rm -rf build/memtest86plus
	cp -a memtest86plus build/
	$(MAKE) -C build/memtest86plus/build/x86_64 mt86plus

# first step: bootstrap minimal system
# alternative to cdebootstrap if it breaks again: https://bugs.debian.org/cgi-bin/bugreport.cgi?bug=928908
#debootstrap --merged-usr --variant=minbase --include=whiptail sid build/bootstrap http://deb.debian.org/debian
#dpkg --root build/bootstrap --install /usr/share/cdebootstrap/cdebootstrap-helper-rc.d.deb
build/bootstrap: | build
	rm -rf build/bootstrap
	cdebootstrap --flavour=minimal --include=whiptail $(DEBIAN_SUITE) build/bootstrap http://deb.debian.org/debian
	rm -rf build/bootstrap/run/*

# second step: build rootfs from bootstrapped system
build/rootfs: build/bootstrap build/rootfs-overlay.deb rootfs.sh rootfs_chroot.sh include.d | build
	DEBIAN_SUITE=$(DEBIAN_SUITE) ./rootfs.sh

# third step: generate unified kernel image (debian-live.efi), root filesystem
# image (rootfs-<sha256>.squashfs), and UEFI disk image containing both
build/image_uefi.bin: image_uefi.sh build/rootfs build/memtest86plus/build/x86_64/mt86plus | build
	./image_uefi.sh
