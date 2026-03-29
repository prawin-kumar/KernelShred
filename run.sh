#!/usr/bin/env bash
# Build and boot a defconfig AMD64 Linux kernel via QEMU.
# Usage: ./run.sh [build|run|uefi|clean]

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
LOG_TAG="run"

LINUX_SRC="${WORK_DIR}/linux-${KERNEL_VERSION}"
ROOTFS="${WORK_DIR}/rootfs"
INITRAMFS="${WORK_DIR}/rootfs.cpio.gz"
DISK_IMAGE="${WORK_DIR}/disk.img"
EFI_MOUNT="${WORK_DIR}/mnt_efi"
BZIMAGE="${LINUX_SRC}/arch/x86/boot/bzImage"

cmd_build() {
    mkdir -p "${WORK_DIR}"
    require_cmd make; require_cmd tar; require_cmd cpio; require_cmd gzip

    if [[ ! -f "${BZIMAGE}" ]]; then
        fetch_kernel_tarball
        tar -xf "${KERNEL_TARBALL}" -C "${WORK_DIR}"
        (
            cd "${LINUX_SRC}"
            make defconfig
            for sym in SERIAL_8250 SERIAL_8250_CONSOLE TTY UNIX \
                       DEVTMPFS DEVTMPFS_MOUNT BLK_DEV_INITRD EFI EFI_STUB; do
                scripts/config --enable "${sym}"
            done
            make olddefconfig
            make -j"$(nproc)"
        )
        log "Kernel: ${BZIMAGE} ($(du -sh "${BZIMAGE}" | cut -f1))"
    fi

    build_busybox
    pack_rootfs "${ROOTFS}" "${INITRAMFS}"
}

cmd_run()   { qemu_boot "${BZIMAGE}" "${INITRAMFS}"; }
cmd_uefi()  { qemu_uefi "${BZIMAGE}" "${INITRAMFS}" "${DISK_IMAGE}" "${EFI_MOUNT}"; }
cmd_clean() { rm -rf "${WORK_DIR}"; }

case "${1:-}" in
    build) cmd_build ;;
    run)   cmd_run   ;;
    uefi)  cmd_uefi  ;;
    clean) cmd_clean ;;
    *)
        echo "Usage: ./run.sh [build|run|uefi|clean]" >&2
        exit 1 ;;
esac
