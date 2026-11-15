# TODO

* Refine integration of the experimental minimal initrd (`initrd/`,
  `initrd.sh`). Currently, it is used whenever `build/initrd-minimal.img`
  exists, while initramfs-tools remains installed. Once the minimal initrd
  has received sufficient testing, consider dropping initramfs-tools entirely
  by installing `linux-initramfs-tool-noop.deb.d` (satisfies the kernel's
  dependency on an initramfs generator without generating one).
* Evaluate [EROFS](https://www.kernel.org/doc/html/latest/filesystems/erofs.html) vs.
  [Squashfs](https://www.kernel.org/doc/html/latest/filesystems/squashfs.html) again.
  As of November 2026, EROFS images are 17% larger and take ~300% more build time.
  Benchmark (TODO: try `mkfs.erofs -zzstd,level=N -C $((1<<20))`):
  ```sh
  time mkfs.erofs -z zstd -Ededupe,fragments,ztailpacking \
  --exclude-path=boot rootfs.erofs rootfs/
  time mksquashfs rootfs rootfs.squashfs -comp zstd -e boot
  ls -l rootfs.erofs rootfs.squashfs
  ```
