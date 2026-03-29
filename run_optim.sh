#!/usr/bin/env bash
# Build and boot an optimised (tinyconfig) AMD64 Linux kernel via QEMU.
# Usage: ./run_optim.sh [build|run|uefi|clean]

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
LOG_TAG="optim"

LINUX_SRC="${WORK_DIR}/linux-${KERNEL_VERSION}-optim"
ROOTFS="${WORK_DIR}/rootfs-optim"
INITRAMFS="${WORK_DIR}/rootfs-optim.cpio.gz"
DISK_IMAGE="${WORK_DIR}/disk-optim.img"
EFI_MOUNT="${WORK_DIR}/mnt_efi_optim"
BZIMAGE="${LINUX_SRC}/arch/x86/boot/bzImage"

cmd_build() {
    mkdir -p "${WORK_DIR}"
    require_cmd make; require_cmd tar; require_cmd cpio; require_cmd gzip

    if [[ ! -f "${BZIMAGE}" ]]; then
        fetch_kernel_tarball
        tar -xf "${KERNEL_TARBALL}" -C "${WORK_DIR}" \
            --transform "s|^linux-${KERNEL_VERSION}|linux-${KERNEL_VERSION}-optim|"
        (
            cd "${LINUX_SRC}"
            make tinyconfig

            for sym in \
                64BIT BINFMT_ELF BINFMT_SCRIPT FUTEX \
                TTY SERIAL_8250 SERIAL_8250_CONSOLE \
                PROC_FS SYSFS TMPFS \
                DEVTMPFS DEVTMPFS_MOUNT \
                BLK_DEV_INITRD \
                BLOCK BLK_DEV_SD ATA ATA_PIIX VIRTIO_BLK SCSI \
                EXT4_FS EXT4_USE_FOR_EXT2 \
                EFI EFI_STUB PCI PCI_MSI ACPI PM; do
                scripts/config --enable "${sym}"
            done

            for sym in \
                EXPERT EMBEDDED CC_OPTIMIZE_FOR_SIZE \
                LD_DEAD_CODE_DATA_ELIMINATION DEBUG_INFO_NONE; do
                scripts/config --enable "${sym}"
            done

            for sym in \
                MODULES KALLSYMS DEBUG_KERNEL FTRACE TRACING_SUPPORT PROFILING \
                X86_MCE MICROCODE MTRR X86_MSR X86_CPUID NUMA \
                SUSPEND HIBERNATION \
                NET IPV6 INET \
                USB_SUPPORT SOUND HID HWMON THERMAL WATCHDOG DRM \
                SYSVIPC COREDUMP SWAP VM_EVENT_COUNTERS SLUB_DEBUG \
                RD_BZIP2 RD_LZMA RD_XZ RD_LZ4 RD_LZO RD_ZSTD; do
                scripts/config --disable "${sym}"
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
cmd_clean() { rm -rf "${LINUX_SRC}" "${ROOTFS}" "${INITRAMFS}" "${DISK_IMAGE}" "${EFI_MOUNT}"; }

case "${1:-}" in
    build) cmd_build ;;
    run)   cmd_run   ;;
    uefi)  cmd_uefi  ;;
    clean) cmd_clean ;;
    *)
        echo "Usage: ./run_optim.sh [build|run|uefi|clean]" >&2
        exit 1 ;;
esac
