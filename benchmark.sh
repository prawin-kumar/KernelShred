#!/usr/bin/env bash
# Compare Normal (defconfig) vs Optimised (tinyconfig) kernel.
# Usage: ./benchmark.sh [prep|bench|report]

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
LOG_TAG="bench"

NORMAL_SRC="${WORK_DIR}/linux-${KERNEL_VERSION}"
OPTIM_SRC="${WORK_DIR}/linux-${KERNEL_VERSION}-optim"
BENCH_ROOTFS="${WORK_DIR}/rootfs-bench"
BENCH_CPIO="${WORK_DIR}/rootfs-bench.cpio.gz"
RESULTS_FILE="${SCRIPT_DIR}/benchmark_results.txt"
RESULTS_DIR="${SCRIPT_DIR}/benchmark_results"
RESULTS_SNAPSHOT="${RESULTS_DIR}/benchmark_$(date +%Y%m%d_%H%M%S).txt"

jobs="${JOBS:-$(nproc 2>/dev/null || echo 1)}"
boot_runs="${BOOT_RUNS:-3}"
boot_timeout="${BOOT_TIMEOUT:-120}"

do_builds() {
    log "Step 1/4 — Building kernels (jobs=${jobs})"
    mkdir -p "${WORK_DIR}"
    export JOBS="${jobs}" CCACHE_DISABLE=1

    build_busybox
    fetch_kernel_tarball

    build_one() {
        local label="$1" script="$2" bzimage="$3" result_var="$4"
        local -n ref="${result_var}"
        if [[ -f "${bzimage}" ]]; then
            log "${label}: bzImage exists — skipping"
            ref=0; return
        fi
        log "Building ${label}..."
        local t0; t0=$(date +%s)
        bash "${SCRIPT_DIR}/${script}" build
        ref=$(( $(date +%s) - t0 ))
        log "${label} built in ${ref}s"
    }

    build_one "Normal (defconfig)"     "run.sh"       "${NORMAL_SRC}/arch/x86/boot/bzImage" normal_build_time
    build_one "Optimised (tinyconfig)" "run_optim.sh" "${OPTIM_SRC}/arch/x86/boot/bzImage"  optim_build_time
}

build_bench_initramfs() {
    log "Step 2/4 — Building benchmark initramfs"
    [[ -f "${BUSYBOX_SRC_DIR}/busybox" ]] || die "BusyBox not found. Run './benchmark.sh' first."

    rm -rf "${BENCH_ROOTFS}"
    mkdir -p "${BENCH_ROOTFS}"/{bin,sbin,etc,proc,sys,dev,tmp,usr/{bin,sbin},var,root}
    chmod 1777 "${BENCH_ROOTFS}/tmp"
    make -C "${BUSYBOX_SRC_DIR}" CONFIG_PREFIX="${BENCH_ROOTFS}" install >/dev/null
    install -m 755 "${SKEL_DIR}/bench_init" "${BENCH_ROOTFS}/init"
    cp "${SKEL_DIR}/etc/passwd" "${BENCH_ROOTFS}/etc/passwd"
    cp "${SKEL_DIR}/etc/group"  "${BENCH_ROOTFS}/etc/group"

    (cd "${BENCH_ROOTFS}" && find . -print0 | cpio --null -ov --format=newc 2>/dev/null) \
        | gzip -9 > "${BENCH_CPIO}"
    log "Bench initramfs: ${BENCH_CPIO} ($(du -sh "${BENCH_CPIO}" | cut -f1))"
}

setup_qemu_accel() {
    if [[ -w /dev/kvm ]]; then
        qemu_accel=(-enable-kvm -cpu host)
    else
        qemu_accel=(-cpu qemu64)
        warn "KVM not available — using software emulation"
    fi
}

_boot_once() {
    local bzimage="$1"
    local tmplog; tmplog=$(mktemp /tmp/bench_boot_XXXXXX.log)
    local t0; t0=$(date +%s%3N)

    timeout "${boot_timeout}" \
        qemu-system-x86_64 "${qemu_accel[@]}" -m 256M \
            -display none -serial "file:${tmplog}" \
            -kernel "${bzimage}" -initrd "${BENCH_CPIO}" \
            -append "console=ttyS0 quiet" \
            -no-reboot -net none \
    2>/dev/null || true

    local t1; t1=$(date +%s%3N)
    if ! grep -q "hello world" "${tmplog}" 2>/dev/null; then
        warn "  'hello world' not found — last 5 lines:"
        tail -5 "${tmplog}" | sed 's/^/    /' >&2
    fi
    rm -f "${tmplog}"
    echo $(( t1 - t0 ))
}

_avg_boot() {
    local label="$1" bzimage="$2"
    local total=0 ms i
    log "Measuring '${label}' boot time (${boot_runs} runs)..."
    for i in $(seq 1 "${boot_runs}"); do
        ms=$(_boot_once "${bzimage}")
        log "  run ${i}: ${ms} ms"
        total=$(( total + ms ))
    done
    echo $(( total / boot_runs ))
}

measure_boot_times() {
    log "Step 3/4 — Measuring QEMU boot times (${boot_runs} runs each)"
    require_cmd timeout; require_cmd qemu-system-x86_64
    setup_qemu_accel
    normal_boot_ms=$(_avg_boot "Normal (defconfig)"    "${NORMAL_SRC}/arch/x86/boot/bzImage")
    optim_boot_ms=$(_avg_boot "Optimised (tinyconfig)" "${OPTIM_SRC}/arch/x86/boot/bzImage")
}

print_report() {
    log "Step 4/4 — Results"

    local normal_bz="${NORMAL_SRC}/arch/x86/boot/bzImage"
    local optim_bz="${OPTIM_SRC}/arch/x86/boot/bzImage"
    local normal_sz; normal_sz=$(du -sh "${normal_bz}" | cut -f1)
    local optim_sz;  optim_sz=$(du -sh "${optim_bz}" | cut -f1)
    local normal_bytes; normal_bytes=$(stat -c%s "${normal_bz}")
    local optim_bytes;  optim_bytes=$(stat -c%s "${optim_bz}")

    local sz_pct=0
    [[ "${normal_bytes}" -gt 0 ]] && sz_pct=$(( (normal_bytes - optim_bytes) * 100 / normal_bytes ))

    local normal_opts; normal_opts=$(grep -c "^CONFIG_.*=y" "${NORMAL_SRC}/.config" 2>/dev/null || echo "?")
    local optim_opts;  optim_opts=$(grep -c "^CONFIG_.*=y" "${OPTIM_SRC}/.config" 2>/dev/null || echo "?")

    local boot_pct=0
    [[ "${normal_boot_ms}" -gt 0 ]] && boot_pct=$(( (normal_boot_ms - optim_boot_ms) * 100 / normal_boot_ms ))

    local build_n="${normal_build_time}s" build_o="${optim_build_time}s"
    [[ "${normal_build_time}" -eq 0 ]] && build_n="(pre-built)"
    [[ "${optim_build_time}" -eq 0 ]]  && build_o="(pre-built)"

    local col1=32 col2=22 col3=22
    _row() { printf "%-${col1}s  %-${col2}s  %-${col3}s\n" "$1" "$2" "$3"; }
    _sep() { printf '%*s  %*s  %*s\n' "${col1}" '' "${col2}" '' "${col3}" '' | tr ' ' '-'; }

    echo ""
    _row "Metric"                             "Normal (defconfig)"  "Optimised (tinyconfig)"
    _sep
    _row "Kernel config base"                 "defconfig"           "tinyconfig"
    _row "CONFIG_*=y options"                 "${normal_opts}"      "${optim_opts}"
    _row "bzImage size"                       "${normal_sz}"        "${optim_sz}"
    _row "bzImage size reduction"             "—"                   "-${sz_pct}%"
    _row "Build time"                         "${build_n}"          "${build_o}"
    _row "Boot time (avg ${boot_runs} runs)"  "${normal_boot_ms} ms" "${optim_boot_ms} ms"
    _row "Boot speedup"                       "—"                   "-${boot_pct}%"
    echo ""

    mkdir -p "${WORK_DIR}" "${RESULTS_DIR}"
    {
        _row "Metric"                             "Normal (defconfig)"  "Optimised (tinyconfig)"
        _sep
        _row "Kernel config base"                 "defconfig"           "tinyconfig"
        _row "CONFIG_*=y options"                 "${normal_opts}"      "${optim_opts}"
        _row "bzImage size"                       "${normal_sz}"        "${optim_sz}"
        _row "bzImage size reduction"             "—"                   "-${sz_pct}%"
        _row "Build time"                         "${build_n}"          "${build_o}"
        _row "Boot time (avg ${boot_runs} runs)"  "${normal_boot_ms} ms" "${optim_boot_ms} ms"
        _row "Boot speedup"                       "—"                   "-${boot_pct}%"
    } > "${RESULTS_FILE}"
    cp "${RESULTS_FILE}" "${RESULTS_SNAPSHOT}"
    log "Results saved → ${RESULTS_FILE}"
}

cmd_prep() {
    log "Preparing for a clean benchmark run"

    if pgrep -x qemu-system-x86_64 >/dev/null 2>&1; then
        pkill -TERM -x qemu-system-x86_64 2>/dev/null || true
        sleep 1
        pgrep -x qemu-system-x86_64 &>/dev/null && pkill -9 -x qemu-system-x86_64 2>/dev/null || true
    fi

    rm -rf "${NORMAL_SRC}" "${OPTIM_SRC}" "${BUSYBOX_SRC_DIR}"
    rm -rf "${WORK_DIR}/rootfs" "${WORK_DIR}/rootfs.cpio.gz" \
           "${WORK_DIR}/rootfs-optim" "${WORK_DIR}/rootfs-optim.cpio.gz" \
           "${BENCH_ROOTFS}" "${BENCH_CPIO}" \
           "${RESULTS_DIR}" "${RESULTS_FILE}"

    if command -v ccache &>/dev/null; then
        ccache --clear 2>/dev/null || true
        ccache --zero-stats 2>/dev/null || true
    fi

    if [[ $EUID -eq 0 ]] || sudo -n true 2>/dev/null; then
        sync
        sudo sh -c 'echo 3 > /proc/sys/vm/drop_caches' 2>/dev/null || true
    fi

    log "Environment is clean. Run: ./benchmark.sh bench"
}

cmd_report() {
    [[ -f "${RESULTS_FILE}" ]] || die "No saved results. Run './benchmark.sh' first."
    echo ""; cat "${RESULTS_FILE}"; echo ""
}

case "${1:-bench}" in
    prep)   cmd_prep ;;
    bench)  do_builds; build_bench_initramfs; measure_boot_times; print_report ;;
    report) cmd_report ;;
    *)      echo "Usage: ./benchmark.sh [prep|bench|report]" >&2; exit 1 ;;
esac
