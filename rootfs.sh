#!/bin/sh -eux

# create clean rootfs from bootstrap
rm -rf --one-file-system build/rootfs
cp -a --reflink=auto build/bootstrap build/rootfs

# configure apt sources
rm -f build/rootfs/etc/apt/sources.list
if [ "$DEBIAN_SUITE" = "sid" ] ; then
	cat >build/rootfs/etc/apt/sources.list.d/debian.sources <<-EOF
		Types: deb
		URIs: http://deb.debian.org/debian/
		Suites: sid
		Components: main contrib non-free non-free-firmware
		Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
	EOF
else
	cat >build/rootfs/etc/apt/sources.list.d/debian.sources <<-EOF
		Types: deb
		URIs: http://deb.debian.org/debian/
		Suites: ${DEBIAN_SUITE} ${DEBIAN_SUITE}-updates ${DEBIAN_SUITE}-backports
		Components: main contrib non-free non-free-firmware
		Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

		Types: deb
		URIs: http://security.debian.org/debian-security/
		Suites: ${DEBIAN_SUITE}-security
		Components: main contrib non-free non-free-firmware
		Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
	EOF
fi

# configure hostname
echo "live" >build/rootfs/etc/hostname
cat >build/rootfs/etc/hosts <<-EOF
	127.0.0.1 localhost
	127.0.1.1 live
EOF

# update resolv.conf (may have changed since bootstrapping)
cat /etc/resolv.conf >build/rootfs/etc/resolv.conf

# install rootfs-overlay package (overlayfs setup via initramfs scripts)
dpkg --root=build/rootfs --install build/rootfs-overlay.deb

# call chroot build script via env and bubblewrap:
#   * clears environment variables (prevents locale issues)
#   * binds /var/cache/apt/archives into chroot to cache downloaded .deb files
#   * partially isolates host system from build process (via minimally
#     populated /dev and /proc mounts)
#   * cleans up reliably (unmount everything and kill any remaining processes)
bwrap --clearenv \
	--setenv DEBIAN_SUITE "$DEBIAN_SUITE" \
	--setenv HOME "$HOME" \
	--setenv PATH "/usr/sbin:/usr/bin:/sbin:/bin" \
	--setenv TERM "$TERM" \
	--setenv USER "$USER" \
	\
	--bind build/rootfs/ / \
	--dev /dev \
	--proc /proc \
	--tmpfs /run \
	--ro-bind /sys /sys \
	--perms 1777 --tmpfs /tmp \
	--file 3 /tmp/rootfs_chroot.sh \
	--bind /var/cache/apt/archives /var/cache/apt/archives \
	\
	--unshare-pid --die-with-parent \
	/bin/sh -eux /tmp/rootfs_chroot.sh 3<rootfs_chroot.sh

# remove cdebootstrap helper that inhibits service invocation
dpkg --root=build/rootfs --purge cdebootstrap-helper-rc.d

# copy files from include.d/ into rootfs with appropriate ownership
# (git retains file modes, but not ownership). --no-overwrite-dir retains
# attributes of existing directories (e.g., /root).
tar -c -C include.d/ --owner=root:0 --group=root:0 etc/ root/ \
	| tar -x -C build/rootfs/ --no-overwrite-dir
tar -c -C include.d/ --owner=user:1000 --group=user:1000 home/user/ \
	| tar -x -C build/rootfs/ --no-overwrite-dir --numeric-owner
