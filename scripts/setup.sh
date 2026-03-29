#!/usr/bin/env bash
# Install and verify build dependencies.
# Usage: ./scripts/setup.sh [check|help]

set -euo pipefail

readonly minimum_go_version="1.21"

readonly -a core_packages=(
    bc bison build-essential bzip2 cpio curl dosfstools flex
    golang-go grub-efi-amd64-bin libelf-dev libncurses-dev libssl-dev
    ovmf parted qemu-system-x86 wget xz-utils
)

log() { echo "[setup] $*"; }
die() { echo "[setup] ERROR: $*" >&2; exit 1; }

require_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing: $1"; }

run_as_root() {
    if [[ ${EUID} -eq 0 ]]; then "$@"; return; fi
    require_cmd sudo; sudo "$@"
}

load_os_release() {
    [[ -r /etc/os-release ]] || die "/etc/os-release not available"
    # shellcheck disable=SC1091
    source /etc/os-release
}

write_official_sources() {
    local sources_file="$1"
    load_os_release
    case "${ID:-}" in
        ubuntu)
            local codename="${VERSION_CODENAME:-${UBUNTU_CODENAME:-}}"
            [[ -n "${codename}" ]] || die "Unable to determine Ubuntu codename"
            cat > "${sources_file}" <<EOF
deb http://archive.ubuntu.com/ubuntu ${codename} main restricted universe multiverse
deb http://archive.ubuntu.com/ubuntu ${codename}-updates main restricted universe multiverse
deb http://archive.ubuntu.com/ubuntu ${codename}-backports main restricted universe multiverse
deb http://security.ubuntu.com/ubuntu ${codename}-security main restricted universe multiverse
EOF
            ;;
        debian)
            local codename="${VERSION_CODENAME:-}"
            [[ -n "${codename}" ]] || die "Unable to determine Debian codename"
            cat > "${sources_file}" <<EOF
deb http://deb.debian.org/debian ${codename} main contrib non-free non-free-firmware
deb http://deb.debian.org/debian ${codename}-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security ${codename}-security main contrib non-free non-free-firmware
EOF
            ;;
        *)
            die "Unsupported distribution '${ID:-unknown}'"
            ;;
    esac
}

apt_with_official_sources() {
    local apt_command=(apt-get)
    local debian_frontend="${DEBIAN_FRONTEND:-}"
    local temp_dir; temp_dir="$(mktemp -d)"
    local sourceparts_dir="${temp_dir}/sources.list.d"
    local sources_file="${temp_dir}/sources.list"
    mkdir -p "${sourceparts_dir}"
    trap 'rm -rf "${temp_dir}"' RETURN

    write_official_sources "${sources_file}"

    apt_command+=(
        -o "Dir::Etc::SourceList=${sources_file}"
        -o "Dir::Etc::SourceParts=${sourceparts_dir}"
        -o "APT::Get::List-Cleanup=0"
    )

    if [[ -n "${debian_frontend}" ]]; then
        run_as_root env DEBIAN_FRONTEND="${debian_frontend}" "${apt_command[@]}" "$@"
        return
    fi
    run_as_root "${apt_command[@]}" "$@"
}

install_packages() {
    require_cmd apt-get
    apt_with_official_sources update
    DEBIAN_FRONTEND=noninteractive apt_with_official_sources install -y "$@"
}

version_is_at_least() {
    local current="$1" expected="$2"
    [[ "$(printf '%s\n%s\n' "${expected}" "${current}" | sort -V | head -n1)" == "${expected}" ]]
}

check_go_version() {
    require_cmd go
    local v; v="$(go version | awk '{print $3}' | sed 's/^go//')"
    version_is_at_least "${v}" "${minimum_go_version}" || \
        die "Go ${minimum_go_version}+ required, found ${v}"
}

check_core_dependencies() {
    local missing=0
    for cmd in bash make gcc tar gzip cpio wget qemu-system-x86_64 parted mkfs.fat grub-install losetup go; do
        command -v "${cmd}" >/dev/null 2>&1 || { echo "missing: ${cmd}" >&2; missing=1; }
    done
    local ovmf; ovmf="$(find /usr/share -name 'OVMF_CODE*.fd' 2>/dev/null | head -n1 || true)"
    [[ -e /usr/share/OVMF/OVMF_CODE.fd ]] || [[ -n "${ovmf}" ]] || { echo "missing: OVMF firmware" >&2; missing=1; }
    [[ ${missing} -eq 0 ]] || die "Dependencies incomplete. Run ./scripts/setup.sh"
    check_go_version
    log "All dependencies OK"
}

cmd_install() {
    install_packages "${core_packages[@]}"
    check_core_dependencies
}

case "${1:-install}" in
    install|deps) cmd_install ;;
    check)        check_core_dependencies ;;
    help|-h|--help)
        echo "Usage: ./scripts/setup.sh [check|help]" >&2 ;;
    *)
        echo "Usage: ./scripts/setup.sh [check|help]" >&2; exit 1 ;;
esac