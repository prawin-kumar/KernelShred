#!/usr/bin/env bash
# Shared helpers for run.sh, run_optim.sh, and benchmark.sh.
# Source this file; do not execute it directly.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}")" && pwd)"
WORK_DIR="${SCRIPT_DIR}/work"
SKEL_DIR="${SCRIPT_DIR}/rootfs_skel"

KERNEL_VERSION="6.12.8"
KERNEL_TARBALL="${WORK_DIR}/linux-${KERNEL_VERSION}.tar.xz"
KERNEL_URL="https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-${KERNEL_VERSION}.tar.xz"

BUSYBOX_VERSION="1.36.1"
BUSYBOX_TARBALL="${WORK_DIR}/busybox-${BUSYBOX_VERSION}.tar.bz2"
BUSYBOX_URL="https://busybox.net/downloads/busybox-${BUSYBOX_VERSION}.tar.bz2"
BUSYBOX_SRC_DIR="${WORK_DIR}/busybox-${BUSYBOX_VERSION}"

log() { echo "[${LOG_TAG:-lib}] $*"; }
die() { echo "[${LOG_TAG:-lib}] ERROR: $*" >&2; exit 1; }
warn() { echo "[${LOG_TAG:-lib}] WARNING: $*" >&2; }

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

download() {
    local url="$1" dest="$2"
    if command -v wget >/dev/null 2>&1; then
        wget -q --show-progress -O "${dest}" "${url}"
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --retry-delay 3 -o "${dest}" "${url}"
    else
        die "Neither wget nor curl found"
    fi
}

fetch_kernel_tarball() {
    [[ -f "${KERNEL_TARBALL}" ]] || download "${KERNEL_URL}" "${KERNEL_TARBALL}"
}

build_busybox() {
    [[ -f "${BUSYBOX_SRC_DIR}/busybox" ]] && return 0
    [[ -f "${BUSYBOX_TARBALL}" ]] || download "${BUSYBOX_URL}" "${BUSYBOX_TARBALL}"
    tar -xf "${BUSYBOX_TARBALL}" -C "${WORK_DIR}"
    (
        cd "${BUSYBOX_SRC_DIR}"
        make defconfig
        sed -i \
            -e 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' \
            -e 's/^CONFIG_WERROR=y/# CONFIG_WERROR is not set/' \
            -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' \
            .config
        make -j"$(nproc)"
    )
    log "BusyBox: ${BUSYBOX_SRC_DIR}/busybox"
}

pack_rootfs() {
    local rootfs_dir="$1" initramfs_path="$2"
    rm -rf "${rootfs_dir}"
    mkdir -p "${rootfs_dir}"/{bin,sbin,etc/init.d,proc,sys,dev,tmp,usr/{bin,sbin},var,root,home}
    chmod 1777 "${rootfs_dir}/tmp"
    make -C "${BUSYBOX_SRC_DIR}" CONFIG_PREFIX="${rootfs_dir}" install >/dev/null
    cp -a "${SKEL_DIR}/etc/." "${rootfs_dir}/etc/"
    chmod +x "${rootfs_dir}/etc/init.d/rcS"
    (cd "${rootfs_dir}" && find . -print0 | cpio --null -ov --format=newc 2>/dev/null) \
        | gzip -9 > "${initramfs_path}"
    log "Initramfs: ${initramfs_path} ($(du -sh "${initramfs_path}" | cut -f1))"
}

qemu_boot() {
    local kernel="$1" initramfs="$2"
    require_cmd qemu-system-x86_64
    [[ -f "${kernel}" ]] || die "Kernel not found: ${kernel}"
    [[ -f "${initramfs}" ]] || die "Initramfs not found: ${initramfs}"
    log "Booting — Ctrl-A X to exit QEMU"
    local accel=(-cpu qemu64)
    [[ -w /dev/kvm ]] && accel=(-enable-kvm -cpu host)
    exec qemu-system-x86_64 "${accel[@]}" -m 256M \
        -kernel "${kernel}" \
        -initrd "${initramfs}" \
        -append "console=ttyS0 rdinit=/sbin/init quiet" \
        -nographic -no-reboot -net none
}

qemu_uefi() {
    local kernel="$1" initramfs="$2" disk_image="$3" efi_mount="$4"
    require_cmd qemu-system-x86_64
    [[ -f "${kernel}" ]] || die "Kernel not found: ${kernel}"
    [[ -f "${initramfs}" ]] || die "Initramfs not found: ${initramfs}"

    rm -f "${disk_image}"
    mkdir -p "${efi_mount}"
    dd if=/dev/zero of="${disk_image}" bs=1M count=128 status=none
    sudo parted -s "${disk_image}" mklabel gpt mkpart ESP fat32 1MiB 100% set 1 esp on

    local loop_device
    loop_device="$(sudo losetup --find --show --partscan "${disk_image}")"
    trap "sudo umount '${efi_mount}' 2>/dev/null; sudo losetup -d '${loop_device}' 2>/dev/null" EXIT

    sudo mkfs.fat -F32 "${loop_device}p1" >/dev/null
    sudo mount "${loop_device}p1" "${efi_mount}"
    sudo mkdir -p "${efi_mount}/boot/grub"
    sudo cp "${kernel}" "${efi_mount}/boot/vmlinuz"
    sudo cp "${initramfs}" "${efi_mount}/boot/initrd.gz"
    sudo grub-install --target=x86_64-efi --efi-directory="${efi_mount}" \
        --boot-directory="${efi_mount}/boot" --removable --no-nvram --recheck
    sudo cp "${SKEL_DIR}/grub.cfg" "${efi_mount}/boot/grub/grub.cfg"
    sudo umount "${efi_mount}"
    sudo losetup -d "${loop_device}"
    trap - EXIT

    local ovmf_firmware
    ovmf_firmware="$(find /usr/share -name 'OVMF_CODE*.fd' 2>/dev/null | head -1)"
    [[ -n "${ovmf_firmware}" ]] || die "OVMF not found. Run ./scripts/setup.sh first."
    log "UEFI boot — type 'poweroff' inside the VM to exit"
    exec qemu-system-x86_64 -m 256M \
        -drive "file=${disk_image},format=raw,cache=none" \
        -drive "if=pflash,format=raw,readonly=on,file=${ovmf_firmware}" \
        -nographic -serial mon:stdio
}
