#!/bin/sh
# ==============================================================================
# sixfrp Client (frppc) Multi-Platform Installer & Service Manager
# Pure POSIX sh (no bashisms)
# Reference style inspired by: https://github.com/mvscode/frps-onekey
# Official website: https://sixfrp.com/
# Repository: https://cnb.cool/sixkun/sixfrp
# ==============================================================================

set -u

PATH="${PATH:+${PATH}:}/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin"
export PATH

PROGRAM_NAME="frppc"
CLI_NAME="frppc-cmd"
SERVICE_NAME="frppc"
CTL_FILENAME="install-frppc.sh"
SCRIPT_VERSION="1.1.0"

CNB_REPO_SLUG="${FRPPC_REPO_SLUG:-sixkun/sixfrp}"
CNB_BASE_URL="${FRPPC_CNB_BASE_URL:-https://cnb.cool/${CNB_REPO_SLUG}}"
GITHUB_RAW_BASE_URL="${FRPPC_GITHUB_RAW_BASE_URL:-https://raw.githubusercontent.com/${CNB_REPO_SLUG}/main}"

SCRIPT_URL_CNB="${FRPPC_SCRIPT_URL:-${CNB_BASE_URL}/-/git/raw/main/install-frppc.sh}"
SCRIPT_URL_GITHUB="${GITHUB_RAW_BASE_URL}/install-frppc.sh"

ROOT_PREFIX="${FRPPC_ROOT_PREFIX:-}"
DEFAULT_INSTALL_DIR="${ROOT_PREFIX}/usr/local/${PROGRAM_NAME}"
DEFAULT_BIN_DIR="${ROOT_PREFIX}/usr/local/bin"

INSTALL_DIR="${FRPPC_INSTALL_DIR:-${DEFAULT_INSTALL_DIR}}"
BIN_DIR="${FRPPC_BIN_DIR:-${DEFAULT_BIN_DIR}}"
EXPLICIT_INSTALL_DIR="${FRPPC_INSTALL_DIR:+1}"
EXPLICIT_BIN_DIR="${FRPPC_BIN_DIR:+1}"
EXPLICIT_WAIT_MOUNTS="${FRPPC_WAIT_MOUNTS:+1}"
CHANNEL="${FRPPC_CHANNEL:-stable}"
TARGET_VERSION="${FRPPC_TARGET_VERSION:-latest}"
DIRECT_ARCHIVE_URL="${FRPPC_ARCHIVE_URL:-}"
ASSUME_YES="${FRPPC_ASSUME_YES:-0}"
FORCE_ACTION="${FRPPC_FORCE:-0}"
PURGE_DATA="${FRPPC_PURGE:-0}"
SKIP_SELF_UPDATE="${FRPPC_NO_SELF_UPDATE:-0}"
LOG_FOLLOW=0
LOG_LINES=50

# Configuration values (can be pre-seeded via flags or environment)
ARG_CLIENT_ID="${FRPPC_ID:-}"
ARG_CLIENT_SECRET="${FRPPC_SECRET:-}"
ARG_RPC_URL="${FRPPC_RPC_URL:-}"
ARG_WAIT_MOUNTS="${FRPPC_WAIT_MOUNTS:-}"
ARG_ENABLE_REMOTE_SHELL="${FRPPC_FEATURES_ENABLE_REMOTE_SHELL:-}"
ARG_TOTP_SECRET="${FRPPC_FEATURES_TOTP_SECRET:-}"
ARG_LOG_LEVEL="${LOG_LEVEL:-}"
ARG_SYNC_INTERVAL="${FRPPC_SYNC_INTERVAL_SECONDS:-}"
ARG_SERVICE_MANAGER="${FRPPC_SERVICE_MANAGER:-}"
ARG_OS="${FRPPC_OS:-}"
ARG_ARCH="${FRPPC_ARCH:-}"

# Runtime globals populated during detection/parsing
C_RED=""
C_GREEN=""
C_YELLOW=""
C_BLUE=""
C_PINK=""
C_CYAN=""
C_BOLD=""
C_RESET=""

OS_NAME=""
OS_DISTRO=""
OS_VERSION=""
ARCH_NAME=""
PLATFORM_KEY=""
PKG_MANAGER=""
SVC_MGR=""
HTTP_CLIENT=""
PROMPT_RESULT=""

REMOTE_VERSION=""
REMOTE_SHA256=""
REMOTE_URL=""
REMOTE_PUB_DATE=""

LOCAL_VERSION=""
LOCAL_SHA256=""

SAVED_ARGS_QUOTED=""
ORIG_ACTION=""
ELEVATE_ENV_FILE="${FRPPC_ELEVATE_ENV_FILE:-}"

# ------------------------------------------------------------------------------
# Terminal Colors & Output Helpers
# ------------------------------------------------------------------------------
init_colors() {
    if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
        _esc=$(printf '\033')
        C_RED="${_esc}[1;31m"
        C_GREEN="${_esc}[1;32m"
        C_YELLOW="${_esc}[1;33m"
        C_BLUE="${_esc}[1;34m"
        C_PINK="${_esc}[1;35m"
        C_CYAN="${_esc}[1;36m"
        C_BOLD="${_esc}[1m"
        C_RESET="${_esc}[0m"
    fi
}

print_banner() {
    if [ "${1:-}" = "clear" ] && [ -t 1 ] && command -v clear >/dev/null 2>&1; then
        clear
    fi
    printf '\n'
    printf '%s+------------------------------------------------------------------+%s\n' "${C_CYAN}" "${C_RESET}"
    printf '%s|   sixfrp Client (frppc) Multi-Platform Installer & Manager       |%s\n' "${C_CYAN}" "${C_RESET}"
    printf '%s|   Pure POSIX sh | systemd / init.d / OpenRC / procd / BSD / Mac  |%s\n' "${C_CYAN}" "${C_RESET}"
    printf '%s+------------------------------------------------------------------+%s\n' "${C_CYAN}" "${C_RESET}"
    printf '\n'
}

log_info() {
    printf '%s[INFO]%s %s\n' "${C_BLUE}" "${C_RESET}" "$*"
}

log_ok() {
    printf '%s[ OK ]%s %s\n' "${C_GREEN}" "${C_RESET}" "$*"
}

log_warn() {
    printf '%s[WARN]%s %s\n' "${C_YELLOW}" "${C_RESET}" "$*" >&2
}

log_err() {
    printf '%s[ERR ]%s %s\n' "${C_RED}" "${C_RESET}" "$*" >&2
}

die() {
    log_err "$*"
    exit 1
}

# ------------------------------------------------------------------------------
# Interactive Input Helpers (POSIX sh, curl | sh safe via /dev/tty)
# ------------------------------------------------------------------------------
has_tty() {
    if [ "${FRPPC_PROMPT_STDIN:-0}" = "1" ]; then
        return 0
    fi
    if [ -t 0 ]; then
        return 0
    fi
    if [ -r /dev/tty ] && [ -w /dev/tty ]; then
        if ( : </dev/tty >/dev/tty ) 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

is_interactive() {
    if [ "${ASSUME_YES}" = "1" ] || [ "${FRPPC_NONINTERACTIVE:-0}" = "1" ]; then
        return 1
    fi
    has_tty
}

# prompt_line <prompt_message> <default_value>
# Result stored in PROMPT_RESULT (no eval, safe for arbitrary secrets)
prompt_line() {
    _pl_msg="$1"
    _pl_def="${2:-}"
    PROMPT_RESULT=""

    if ! is_interactive; then
        PROMPT_RESULT="${_pl_def}"
        return 0
    fi

    if [ -n "${_pl_def}" ]; then
        _pl_full="${_pl_msg} [默认: ${_pl_def}]: "
    else
        _pl_full="${_pl_msg}: "
    fi

    if [ "${FRPPC_PROMPT_STDIN:-0}" = "1" ] || [ -t 0 ]; then
        printf '%s' "${_pl_full}"
        if ! IFS= read -r PROMPT_RESULT; then
            PROMPT_RESULT=""
        fi
    else
        printf '%s' "${_pl_full}" >/dev/tty
        if ! IFS= read -r PROMPT_RESULT </dev/tty; then
            PROMPT_RESULT=""
        fi
    fi

    # Trim leading/trailing carriage returns
    PROMPT_RESULT=$(printf '%s' "${PROMPT_RESULT}" | tr -d '\r')
    if [ -z "${PROMPT_RESULT}" ]; then
        PROMPT_RESULT="${_pl_def}"
    fi
}

# prompt_secret <prompt_message> <default_value>
prompt_secret() {
    _ps_msg="$1"
    _ps_def="${2:-}"
    if [ -n "${_ps_def}" ]; then
        _ps_masked=$(mask_secret "${_ps_def}")
        prompt_line "${_ps_msg} (直接回车保持 ${C_YELLOW}${_ps_masked}${C_RESET})" ""
        if [ -z "${PROMPT_RESULT}" ]; then
            PROMPT_RESULT="${_ps_def}"
        fi
    else
        prompt_line "${_ps_msg}" ""
    fi
}

# prompt_yes_no <question> <default_y_or_n>
# Returns 0 for yes, 1 for no
prompt_yes_no() {
    _pyn_msg="$1"
    _pyn_def="${2:-y}"

    if [ "${ASSUME_YES}" = "1" ]; then
        return 0
    fi
    if ! is_interactive; then
        case "${_pyn_def}" in
            [yY]*) return 0 ;;
            *) return 1 ;;
        esac
    fi

    case "${_pyn_def}" in
        [yY]*) _pyn_hint="[Y/n]" ;;
        *) _pyn_hint="[y/N]" ;;
    esac

    if [ "${FRPPC_PROMPT_STDIN:-0}" = "1" ] || [ -t 0 ]; then
        printf '%s %s: ' "${_pyn_msg}" "${_pyn_hint}"
        if ! IFS= read -r _pyn_ans; then
            _pyn_ans=""
        fi
    else
        printf '%s %s: ' "${_pyn_msg}" "${_pyn_hint}" >/dev/tty
        if ! IFS= read -r _pyn_ans </dev/tty; then
            _pyn_ans=""
        fi
    fi

    _pyn_ans=$(printf '%s' "${_pyn_ans}" | tr -d '\r \t')
    if [ -z "${_pyn_ans}" ]; then
        _pyn_ans="${_pyn_def}"
    fi

    case "${_pyn_ans}" in
        [yY]|[yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}

mask_secret() {
    _ms_val="${1:-}"
    _ms_len=${#_ms_val}
    if [ "${_ms_len}" -eq 0 ]; then
        printf '(未设置)'
    elif [ "${_ms_len}" -le 6 ]; then
        printf '******'
    else
        _ms_head=$(printf '%s' "${_ms_val}" | cut -c1-3)
        _ms_tail=$(printf '%s' "${_ms_val}" | cut -c$((_ms_len - 2))-"${_ms_len}")
        printf '%s***%s' "${_ms_head}" "${_ms_tail}"
    fi
}

# ------------------------------------------------------------------------------
# Root Privilege Check & Interactive Root Escalation Helpers
# ------------------------------------------------------------------------------
shell_quote() {
    printf "'"
    printf '%s' "${1:-}" | sed "s/'/'\\\\''/g"
    printf "'"
}

is_root() {
    if [ "${FRPPC_ALLOW_NON_ROOT:-0}" = "1" ] || [ "${FRPPC_FAKE_ROOT:-0}" = "1" ]; then
        return 0
    fi
    [ "$(id -u)" -eq 0 ]
}

path_writable_or_creatable() {
    _pwc_p="$1"
    while [ ! -e "${_pwc_p}" ]; do
        _pwc_parent=$(dirname "${_pwc_p}")
        if [ "${_pwc_parent}" = "${_pwc_p}" ]; then
            break
        fi
        _pwc_p="${_pwc_parent}"
    done
    [ -w "${_pwc_p}" ]
}

detect_priv_escalator() {
    if [ -n "${FRPPC_SUDO_CMD:-}" ]; then
        if command -v "${FRPPC_SUDO_CMD}" >/dev/null 2>&1; then
            printf '%s' "${FRPPC_SUDO_CMD}"
            return 0
        fi
        printf ''
        return 1
    fi
    for _dpe_cmd in sudo doas su; do
        if command -v "${_dpe_cmd}" >/dev/null 2>&1; then
            printf '%s' "${_dpe_cmd}"
            return 0
        fi
    done
    printf ''
    return 1
}

write_elevate_env_file() {
    _weef_dir="$1"
    _weef_path="${_weef_dir}/env"
    _weef_umask=$(umask)
    umask 077
    cat <<EOF > "${_weef_path}"
FRPPC_ELEVATED=1
ROOT_PREFIX=$(format_env_val "${ROOT_PREFIX}")
INSTALL_DIR=$(format_env_val "${INSTALL_DIR}")
BIN_DIR=$(format_env_val "${BIN_DIR}")
EXPLICIT_INSTALL_DIR=$(format_env_val "${EXPLICIT_INSTALL_DIR}")
EXPLICIT_BIN_DIR=$(format_env_val "${EXPLICIT_BIN_DIR}")
EXPLICIT_WAIT_MOUNTS=$(format_env_val "${EXPLICIT_WAIT_MOUNTS}")
CHANNEL=$(format_env_val "${CHANNEL}")
TARGET_VERSION=$(format_env_val "${TARGET_VERSION}")
DIRECT_ARCHIVE_URL=$(format_env_val "${DIRECT_ARCHIVE_URL}")
ASSUME_YES=$(format_env_val "${ASSUME_YES}")
FORCE_ACTION=$(format_env_val "${FORCE_ACTION}")
PURGE_DATA=$(format_env_val "${PURGE_DATA}")
ARG_CLIENT_ID=$(format_env_val "${ARG_CLIENT_ID}")
ARG_CLIENT_SECRET=$(format_env_val "${ARG_CLIENT_SECRET}")
ARG_RPC_URL=$(format_env_val "${ARG_RPC_URL}")
ARG_WAIT_MOUNTS=$(format_env_val "${ARG_WAIT_MOUNTS}")
ARG_ENABLE_REMOTE_SHELL=$(format_env_val "${ARG_ENABLE_REMOTE_SHELL}")
ARG_TOTP_SECRET=$(format_env_val "${ARG_TOTP_SECRET}")
ARG_LOG_LEVEL=$(format_env_val "${ARG_LOG_LEVEL}")
ARG_SYNC_INTERVAL=$(format_env_val "${ARG_SYNC_INTERVAL}")
ARG_SERVICE_MANAGER=$(format_env_val "${ARG_SERVICE_MANAGER}")
ARG_OS=$(format_env_val "${ARG_OS}")
ARG_ARCH=$(format_env_val "${ARG_ARCH}")
FRPPC_SUMMARY_URL=$(format_env_val "${FRPPC_SUMMARY_URL:-}")
CNB_REPO_SLUG=$(format_env_val "${CNB_REPO_SLUG}")
CNB_BASE_URL=$(format_env_val "${CNB_BASE_URL}")
FRPPC_PROMPT_STDIN=$(format_env_val "${FRPPC_PROMPT_STDIN:-0}")
FRPPC_NONINTERACTIVE=$(format_env_val "${FRPPC_NONINTERACTIVE:-0}")
EOF
    umask "${_weef_umask}"
    chmod 600 "${_weef_path}"
    printf '%s' "${_weef_path}"
}

load_elevate_env_file() {
    _leef_path="$1"
    if [ ! -r "${_leef_path}" ]; then
        return 0
    fi
    FRPPC_ELEVATED=$(read_kv_file "${_leef_path}" "FRPPC_ELEVATED")
    export FRPPC_ELEVATED
    ROOT_PREFIX=$(read_kv_file "${_leef_path}" "ROOT_PREFIX")
    DEFAULT_INSTALL_DIR="${ROOT_PREFIX}/usr/local/${PROGRAM_NAME}"
    DEFAULT_BIN_DIR="${ROOT_PREFIX}/usr/local/bin"
    INSTALL_DIR=$(read_kv_file "${_leef_path}" "INSTALL_DIR")
    BIN_DIR=$(read_kv_file "${_leef_path}" "BIN_DIR")
    EXPLICIT_INSTALL_DIR=$(read_kv_file "${_leef_path}" "EXPLICIT_INSTALL_DIR")
    EXPLICIT_BIN_DIR=$(read_kv_file "${_leef_path}" "EXPLICIT_BIN_DIR")
    EXPLICIT_WAIT_MOUNTS=$(read_kv_file "${_leef_path}" "EXPLICIT_WAIT_MOUNTS")
    CHANNEL=$(read_kv_file "${_leef_path}" "CHANNEL")
    TARGET_VERSION=$(read_kv_file "${_leef_path}" "TARGET_VERSION")
    DIRECT_ARCHIVE_URL=$(read_kv_file "${_leef_path}" "DIRECT_ARCHIVE_URL")
    ASSUME_YES=$(read_kv_file "${_leef_path}" "ASSUME_YES")
    FORCE_ACTION=$(read_kv_file "${_leef_path}" "FORCE_ACTION")
    PURGE_DATA=$(read_kv_file "${_leef_path}" "PURGE_DATA")
    ARG_CLIENT_ID=$(read_kv_file "${_leef_path}" "ARG_CLIENT_ID")
    ARG_CLIENT_SECRET=$(read_kv_file "${_leef_path}" "ARG_CLIENT_SECRET")
    ARG_RPC_URL=$(read_kv_file "${_leef_path}" "ARG_RPC_URL")
    ARG_WAIT_MOUNTS=$(read_kv_file "${_leef_path}" "ARG_WAIT_MOUNTS")
    ARG_ENABLE_REMOTE_SHELL=$(read_kv_file "${_leef_path}" "ARG_ENABLE_REMOTE_SHELL")
    ARG_TOTP_SECRET=$(read_kv_file "${_leef_path}" "ARG_TOTP_SECRET")
    ARG_LOG_LEVEL=$(read_kv_file "${_leef_path}" "ARG_LOG_LEVEL")
    ARG_SYNC_INTERVAL=$(read_kv_file "${_leef_path}" "ARG_SYNC_INTERVAL")
    ARG_SERVICE_MANAGER=$(read_kv_file "${_leef_path}" "ARG_SERVICE_MANAGER")
    ARG_OS=$(read_kv_file "${_leef_path}" "ARG_OS")
    ARG_ARCH=$(read_kv_file "${_leef_path}" "ARG_ARCH")
    _leef_sum=$(read_kv_file "${_leef_path}" "FRPPC_SUMMARY_URL")
    if [ -n "${_leef_sum}" ]; then
        FRPPC_SUMMARY_URL="${_leef_sum}"
    fi
    _leef_slug=$(read_kv_file "${_leef_path}" "CNB_REPO_SLUG")
    [ -n "${_leef_slug}" ] && CNB_REPO_SLUG="${_leef_slug}"
    _leef_base=$(read_kv_file "${_leef_path}" "CNB_BASE_URL")
    [ -n "${_leef_base}" ] && CNB_BASE_URL="${_leef_base}"
    FRPPC_PROMPT_STDIN=$(read_kv_file "${_leef_path}" "FRPPC_PROMPT_STDIN")
    FRPPC_NONINTERACTIVE=$(read_kv_file "${_leef_path}" "FRPPC_NONINTERACTIVE")
    rm -f "${_leef_path}" 2>/dev/null || true
}

create_secure_elevate_dir() {
    _csed_dir=$(umask 077 && mktemp -d /tmp/frppc-elevate.XXXXXX 2>/dev/null || true)
    if [ -z "${_csed_dir}" ] || [ ! -d "${_csed_dir}" ]; then
        _csed_try=0
        while [ "${_csed_try}" -lt 50 ]; do
            _csed_cand="/tmp/frppc-elevate.$$.${_csed_try}"
            if (umask 077 && mkdir "${_csed_cand}") 2>/dev/null; then
                _csed_dir="${_csed_cand}"
                break
            fi
            _csed_try=$((_csed_try + 1))
        done
    fi
    if [ -z "${_csed_dir}" ] || [ ! -d "${_csed_dir}" ]; then
        printf ''
        return 1
    fi
    chmod 711 "${_csed_dir}" 2>/dev/null || true
    printf '%s' "${_csed_dir}"
}

prepare_elevate_script() {
    _pes_dir="$1"
    _pes_tmp="${_pes_dir}/script.sh"
    if [ -f "$0" ] && [ -r "$0" ] && grep -q 'sixfrp Client (frppc)' "$0" 2>/dev/null; then
        cp -f "$0" "${_pes_tmp}"
        chmod 755 "${_pes_tmp}"
        printf '%s' "${_pes_tmp}"
        return 0
    fi
    # Fallback for curl ... | sh execution where $0 is "sh"
    _pes_body=$(http_fetch_stdout "${SCRIPT_URL_CNB}" 2>/dev/null || http_fetch_stdout "${SCRIPT_URL_GITHUB}" 2>/dev/null || true)
    if [ -n "${_pes_body}" ] && printf '%s\n' "${_pes_body}" | grep -q 'sixfrp Client (frppc)' && printf '%s\n' "${_pes_body}" | grep -q '^main "\$@"'; then
        printf '%s\n' "${_pes_body}" > "${_pes_tmp}"
        if /bin/sh -n "${_pes_tmp}" 2>/dev/null; then
            chmod 755 "${_pes_tmp}"
            printf '%s' "${_pes_tmp}"
            return 0
        fi
    fi
    rm -f "${_pes_tmp}" 2>/dev/null || true
    printf ''
    return 1
}

# prompt_root_escalation <reason> [action_override] [allow_decline=0|1]
# If already root, returns 0.
# If non-root, prompts user to escalate via sudo/doas/su and re-executes script as root
# (exiting current process with elevated child's exit code).
# If allow_decline=1 and user declines (or escalation unavailable), returns 1 to caller.
prompt_root_escalation() {
    _pre_reason="$1"
    _pre_action="${2:-}"
    _pre_allow_decline="${3:-0}"
    _pre_post_yes="${4:-0}"

    if is_root; then
        return 0
    fi

    if [ "${FRPPC_ELEVATED:-0}" = "1" ]; then
        die "提权后仍未获得 root 权限 (UID=$(id -u))，请直接使用 root 账户运行。"
    fi

    _pre_tool=$(detect_priv_escalator || true)
    if [ -z "${_pre_tool}" ]; then
        if [ "${_pre_allow_decline}" = "1" ]; then
            log_warn "${_pre_reason} 需要 root 权限，但系统未检测到 sudo / doas / su。"
            return 1
        fi
        die "${_pre_reason} 需要 root 权限，但系统未找到 sudo / doas / su，请切换至 root 用户后重试。"
    fi

    log_warn "${_pre_reason} 需要 root 权限。"

    # Verify non-interactive / headless feasibility before invoking password prompt
    if ! has_tty; then
        _pre_pwless=0
        case "${_pre_tool}" in
            *sudo) "${_pre_tool}" -n true >/dev/null 2>&1 && _pre_pwless=1 ;;
            *doas) "${_pre_tool}" -n true >/dev/null 2>&1 && _pre_pwless=1 ;;
        esac
        if [ "${_pre_pwless}" -ne 1 ]; then
            if [ "${_pre_allow_decline}" = "1" ]; then
                return 1
            fi
            die "当前为非 root 用户且无交互式终端输入提权密码，请使用 root 或配置免密 ${_pre_tool} 运行。"
        fi
    elif [ "${ASSUME_YES}" != "1" ]; then
        if ! prompt_yes_no "是否通过 ${_pre_tool} 提权至 root 继续?" "y"; then
            if [ "${_pre_allow_decline}" = "1" ]; then
                return 1
            fi
            log_info "已取消 root 提权。"
            exit 1
        fi
    fi

    _pre_dir=$(create_secure_elevate_dir || true)
    if [ -z "${_pre_dir}" ]; then
        if [ "${_pre_allow_decline}" = "1" ]; then
            return 1
        fi
        die "无法在 /tmp 创建安全提权临时目录。"
    fi
    trap 'rm -rf "${_pre_dir}" 2>/dev/null || true; exit 130' INT TERM

    _pre_script=$(prepare_elevate_script "${_pre_dir}" || true)
    if [ -z "${_pre_script}" ]; then
        rm -rf "${_pre_dir}" 2>/dev/null || true
        trap - INT TERM
        if [ "${_pre_allow_decline}" = "1" ]; then
            return 1
        fi
        die "无法准备提权执行脚本，请先下载 install-frppc.sh 到本地后再运行。"
    fi

    _pre_env_file=$(write_elevate_env_file "${_pre_dir}")
    _pre_args="$(shell_quote "--elevate-env-file") $(shell_quote "${_pre_env_file}") $(shell_quote "--no-self-update")"
    if [ -z "${ORIG_ACTION}" ] && [ -n "${_pre_action}" ]; then
        _pre_args="${_pre_args} $(shell_quote "${_pre_action}")"
    fi
    if [ -n "${SAVED_ARGS_QUOTED}" ]; then
        _pre_args="${_pre_args} ${SAVED_ARGS_QUOTED}"
    fi
    if [ "${_pre_post_yes}" = "1" ]; then
        _pre_args="${_pre_args} $(shell_quote "-y")"
    fi

    log_info "正在通过 ${_pre_tool} 请求 root 权限 ..."
    _pre_rc=0
    case "${_pre_tool}" in
        *su)
            _pre_cmd="/bin/sh $(shell_quote "${_pre_script}") ${_pre_args}"
            "${_pre_tool}" root -c "${_pre_cmd}" || _pre_rc=$?
            ;;
        *)
            eval "set -- ${_pre_args}"
            "${_pre_tool}" /bin/sh "${_pre_script}" "$@" || _pre_rc=$?
            ;;
    esac

    # If sudo failed interactively (e.g. user not in sudoers) and su exists, offer su fallback
    if [ "${_pre_rc}" -ne 0 ] && [ -f "${_pre_env_file}" ] && [ "${_pre_tool}" = "sudo" ] && command -v su >/dev/null 2>&1 && is_interactive; then
        if prompt_yes_no "sudo 提权未成功，是否改用 su 切换至 root 账户继续?" "y"; then
            _pre_rc=0
            _pre_cmd="/bin/sh $(shell_quote "${_pre_script}") ${_pre_args}"
            su root -c "${_pre_cmd}" || _pre_rc=$?
        fi
    fi

    rm -rf "${_pre_dir}" 2>/dev/null || true
    trap - INT TERM
    exit "${_pre_rc}"
}

# ------------------------------------------------------------------------------
# Multi-Platform OS, Distro, Architecture & Service Manager Detection
# ------------------------------------------------------------------------------
detect_endian() {
    # Returns "le" or "be"
    if command -v lscpu >/dev/null 2>&1; then
        _de_bo=$(lscpu 2>/dev/null | awk -F: '/Byte Order/ {print $2}')
        case "${_de_bo}" in
            *[Ll]ittle*) printf 'le'; return 0 ;;
            *[Bb]ig*) printf 'be'; return 0 ;;
        esac
    fi
    # Inspect ELF header EI_DATA byte (offset 5: 01 = little-endian, 02 = big-endian)
    for _de_bin in /bin/sh /usr/bin/env /bin/ls; do
        if [ -r "${_de_bin}" ] && command -v od >/dev/null 2>&1; then
            _de_magic=$(od -An -tx1 -N4 "${_de_bin}" 2>/dev/null | tr -d ' \t\n')
            if [ "${_de_magic}" = "7f454c46" ]; then
                _de_byte=$(od -An -tx1 -j5 -N1 "${_de_bin}" 2>/dev/null | tr -d ' \t\n')
                case "${_de_byte}" in
                    01) printf 'le'; return 0 ;;
                    02) printf 'be'; return 0 ;;
                esac
            fi
        fi
    done
    if [ -r /proc/cpuinfo ]; then
        if grep -qi "little endian" /proc/cpuinfo 2>/dev/null; then
            printf 'le'
            return 0
        fi
    fi
    # Fallback via printf byte check where coreutils/od available
    printf 'be'
}

detect_os() {
    if [ -n "${ARG_OS}" ]; then
        OS_NAME=$(printf '%s' "${ARG_OS}" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')
    else
        _do_uname=$(uname -s 2>/dev/null || printf 'unknown')
        case "${_do_uname}" in
            Linux|linux) OS_NAME="linux" ;;
            Darwin|darwin) OS_NAME="darwin" ;;
            FreeBSD|freebsd) OS_NAME="freebsd" ;;
            OpenBSD|openbsd) OS_NAME="openbsd" ;;
            MINGW*|MSYS*|CYGWIN*|Windows_NT)
                die "检测到 Windows Shell 环境 (${_do_uname})。Windows 请直接下载对应压缩包: ${CNB_BASE_URL}/-/releases"
                ;;
            *)
                die "不支持的操作系统: ${_do_uname} (支持: Linux, macOS/Darwin, FreeBSD, OpenBSD)"
                ;;
        esac
    fi

    OS_DISTRO="${OS_NAME}"
    OS_VERSION=""

    case "${OS_NAME}" in
        linux)
            if [ -f "${ROOT_PREFIX}/etc/openwrt_release" ]; then
                OS_DISTRO="OpenWrt"
                OS_VERSION=$(awk -F"'" '/DISTRIB_RELEASE/ {print $2; exit}' "${ROOT_PREFIX}/etc/openwrt_release" 2>/dev/null)
            elif [ -f "${ROOT_PREFIX}/etc/os-release" ]; then
                OS_DISTRO=$(
                    . "${ROOT_PREFIX}/etc/os-release" 2>/dev/null
                    printf '%s' "${NAME:-${ID:-Linux}}"
                )
                OS_VERSION=$(
                    . "${ROOT_PREFIX}/etc/os-release" 2>/dev/null
                    printf '%s' "${VERSION_ID:-}"
                )
            elif [ -f "${ROOT_PREFIX}/etc/alpine-release" ]; then
                OS_DISTRO="Alpine Linux"
                OS_VERSION=$(cat "${ROOT_PREFIX}/etc/alpine-release" 2>/dev/null)
            elif [ -f "${ROOT_PREFIX}/etc/redhat-release" ]; then
                OS_DISTRO=$(cat "${ROOT_PREFIX}/etc/redhat-release" 2>/dev/null)
            elif [ -f "${ROOT_PREFIX}/etc/debian_version" ]; then
                OS_DISTRO="Debian"
                OS_VERSION=$(cat "${ROOT_PREFIX}/etc/debian_version" 2>/dev/null)
            elif [ -f "${ROOT_PREFIX}/etc/issue" ]; then
                OS_DISTRO=$(head -n 1 "${ROOT_PREFIX}/etc/issue" 2>/dev/null | sed 's/\\.*$//')
            fi
            ;;
        darwin)
            OS_DISTRO="macOS"
            if command -v sw_vers >/dev/null 2>&1; then
                OS_VERSION=$(sw_vers -productVersion 2>/dev/null || true)
            else
                OS_VERSION=$(uname -r 2>/dev/null || true)
            fi
            ;;
        freebsd)
            OS_DISTRO="FreeBSD"
            if command -v freebsd-version >/dev/null 2>&1; then
                OS_VERSION=$(freebsd-version 2>/dev/null || true)
            else
                OS_VERSION=$(uname -r 2>/dev/null || true)
            fi
            ;;
        openbsd)
            OS_DISTRO="OpenBSD"
            OS_VERSION=$(uname -r 2>/dev/null || true)
            ;;
        *)
            die "不支持的目标系统: ${OS_NAME}"
            ;;
    esac

    # Detect system package manager
    PKG_MANAGER=""
    for _pm in apt-get dnf yum apk opkg pacman zypper pkg pkg_add; do
        if command -v "${_pm}" >/dev/null 2>&1; then
            PKG_MANAGER="${_pm}"
            break
        fi
    done
}

detect_arch() {
    if [ -n "${ARG_ARCH}" ]; then
        _da_raw=$(printf '%s' "${ARG_ARCH}" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')
    else
        _da_raw=$(uname -m 2>/dev/null || printf 'unknown')
    fi

    case "${_da_raw}" in
        x86_64|amd64|x64)
            ARCH_NAME="x64"
            ;;
        aarch64|arm64|armv8b|armv8)
            ARCH_NAME="arm64"
            ;;
        armv8l|armv7|armv7l|armv7hf|armhf)
            # Verify VFP hard-float support on Linux ARMv7 (some NAS SoCs lack VFP)
            ARCH_NAME="armv7"
            if [ -z "${ARG_ARCH}" ] && [ -r /proc/cpuinfo ]; then
                if grep -qi "^Features" /proc/cpuinfo 2>/dev/null; then
                    if ! grep -i "^Features" /proc/cpuinfo 2>/dev/null | grep -qi "vfp"; then
                        ARCH_NAME="arm"
                    fi
                fi
            fi
            ;;
        armv5*|armv6*|armel)
            ARCH_NAME="arm"
            ;;
        arm)
            if [ -z "${ARG_ARCH}" ] && [ -r /proc/cpuinfo ] && grep -qi "v7" /proc/cpuinfo 2>/dev/null && grep -qi "vfp" /proc/cpuinfo 2>/dev/null; then
                ARCH_NAME="armv7"
            else
                ARCH_NAME="arm"
            fi
            ;;
        loongarch64|loong64)
            ARCH_NAME="loong64"
            ;;
        riscv64)
            ARCH_NAME="riscv64"
            ;;
        mips64el|mips64le)
            ARCH_NAME="mips64le"
            ;;
        mipsel|mipsle)
            ARCH_NAME="mipsle"
            ;;
        mips64)
            if [ -n "${ARG_ARCH}" ]; then
                ARCH_NAME="mips64"
            elif [ "$(detect_endian)" = "le" ]; then
                ARCH_NAME="mips64le"
            else
                ARCH_NAME="mips64"
            fi
            ;;
        mips)
            if [ -n "${ARG_ARCH}" ]; then
                ARCH_NAME="mips"
            elif [ "$(detect_endian)" = "le" ]; then
                ARCH_NAME="mipsle"
            else
                ARCH_NAME="mips"
            fi
            ;;
        i386|i486|i586|i686|x86)
            die "当前架构为 32 位 x86 (${_da_raw})，官方暂未提供 386 预编译包，请从源码编译。"
            ;;
        *)
            die "无法识别或不支持的 CPU 架构: ${_da_raw}"
            ;;
    esac

    PLATFORM_KEY="${PROGRAM_NAME}-${OS_NAME}-${ARCH_NAME}"

    # Validate OS + ARCH combination against published release matrix
    case "${OS_NAME}-${ARCH_NAME}" in
        linux-x64|linux-arm64|linux-armv7|linux-arm|linux-loong64|linux-riscv64|linux-mips|linux-mipsle|linux-mips64|linux-mips64le)
            ;;
        darwin-x64|darwin-arm64)
            ;;
        freebsd-x64|openbsd-x64)
            ;;
        *)
            die "官方暂未提供平台 ${OS_NAME}/${ARCH_NAME} (${PLATFORM_KEY}) 的预编译包。"
            ;;
    esac
}

detect_service_manager() {
    if [ -n "${ARG_SERVICE_MANAGER}" ]; then
        SVC_MGR="${ARG_SERVICE_MANAGER}"
        return 0
    fi

    # Keep previously recorded service manager if already installed
    if [ -r "${INSTALL_DIR}/.metadata" ]; then
        _dsm_saved=$(read_kv_file "${INSTALL_DIR}/.metadata" "SERVICE_MANAGER")
        if [ -n "${_dsm_saved}" ]; then
            SVC_MGR="${_dsm_saved}"
            return 0
        fi
    fi

    case "${OS_NAME}" in
        linux)
            # Priority 1: If systemd is active on the host, always install root systemd service
            if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
                SVC_MGR="systemd"
            elif [ -f /etc/openwrt_release ] && [ -f /etc/rc.common ]; then
                SVC_MGR="procd"
            elif command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1 && [ -x /sbin/openrc-run ]; then
                SVC_MGR="openrc"
            else
                SVC_MGR="initd"
            fi
            ;;
        darwin)
            if command -v launchctl >/dev/null 2>&1; then
                SVC_MGR="launchd"
            else
                SVC_MGR="none"
            fi
            ;;
        freebsd)
            SVC_MGR="freebsd-rcd"
            ;;
        openbsd)
            SVC_MGR="openbsd-rcd"
            ;;
        *)
            SVC_MGR="initd"
            ;;
    esac
}

detect_platform_all() {
    detect_os
    detect_arch
    load_local_install_info
    detect_service_manager
}

# ------------------------------------------------------------------------------
# Dependencies & HTTP / SHA256 Helpers
# ------------------------------------------------------------------------------
install_pkg() {
    _ip_pkgs="$*"
    log_info "正在尝试安装依赖工具: ${_ip_pkgs} ..."
    case "${PKG_MANAGER}" in
        apt-get)
            DEBIAN_FRONTEND=noninteractive apt-get update -y && DEBIAN_FRONTEND=noninteractive apt-get install -y ${_ip_pkgs}
            ;;
        dnf)
            dnf install -y ${_ip_pkgs}
            ;;
        yum)
            yum install -y ${_ip_pkgs}
            ;;
        apk)
            apk add --no-cache ${_ip_pkgs}
            ;;
        opkg)
            opkg update && opkg install ${_ip_pkgs}
            ;;
        pacman)
            pacman -Sy --noconfirm ${_ip_pkgs}
            ;;
        zypper)
            zypper --non-interactive install ${_ip_pkgs}
            ;;
        pkg)
            ASSUME_ALWAYS_YES=yes pkg install -y ${_ip_pkgs}
            ;;
        pkg_add)
            pkg_add ${_ip_pkgs}
            ;;
        *)
            return 1
            ;;
    esac
}

ensure_dependencies() {
    if command -v curl >/dev/null 2>&1; then
        HTTP_CLIENT="curl"
    elif command -v wget >/dev/null 2>&1; then
        HTTP_CLIENT="wget"
    else
        if ! is_root; then
            prompt_root_escalation "通过包管理器 (${PKG_MANAGER:-pkg}) 安装依赖 (curl/wget)" "" "0"
        fi
        install_pkg curl ca-certificates || install_pkg wget ca-certificates || true
        if command -v curl >/dev/null 2>&1; then
            HTTP_CLIENT="curl"
        elif command -v wget >/dev/null 2>&1; then
            HTTP_CLIENT="wget"
        else
            die "未找到 curl 或 wget，请先手动安装 curl 或 wget。"
        fi
    fi

    if ! command -v tar >/dev/null 2>&1; then
        if ! is_root; then
            prompt_root_escalation "通过包管理器 (${PKG_MANAGER:-pkg}) 安装依赖 (tar)" "" "0"
        fi
        install_pkg tar gzip || die "未找到 tar 命令，请先安装 tar。"
    fi
}

init_http_client() {
    if [ -n "${HTTP_CLIENT}" ]; then
        return 0
    fi
    if command -v curl >/dev/null 2>&1; then
        HTTP_CLIENT="curl"
        return 0
    fi
    if command -v wget >/dev/null 2>&1; then
        HTTP_CLIENT="wget"
        return 0
    fi
    return 1
}

# http_fetch_stdout <url>
http_fetch_stdout() {
    _hfs_url="$1"
    init_http_client || return 1
    if [ "${HTTP_CLIENT}" = "curl" ]; then
        curl -fsSL --connect-timeout 15 --max-time 60 "${_hfs_url}"
    else
        wget -qO- -T 30 "${_hfs_url}"
    fi
}

# http_download <url> <output_file>
http_download() {
    _hd_url="$1"
    _hd_out="$2"
    init_http_client || return 1
    if [ "${HTTP_CLIENT}" = "curl" ]; then
        if [ -t 1 ]; then
            curl -fL --connect-timeout 15 --max-time 300 --progress-bar -o "${_hd_out}" "${_hd_url}"
        else
            curl -fsSL --connect-timeout 15 --max-time 300 -o "${_hd_out}" "${_hd_url}"
        fi
    else
        if [ -t 1 ] && wget --help 2>&1 | grep -q -- '--show-progress'; then
            wget -q --show-progress -T 60 -O "${_hd_out}" "${_hd_url}"
        else
            wget -q -T 60 -O "${_hd_out}" "${_hd_url}"
        fi
    fi
}

compute_sha256() {
    _cs_file="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "${_cs_file}" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "${_cs_file}" | awk '{print $1}'
    elif command -v sha256 >/dev/null 2>&1; then
        # FreeBSD / OpenBSD sha256 -q
        sha256 -q "${_cs_file}" 2>/dev/null || sha256 "${_cs_file}" | awk '{print $NF}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "${_cs_file}" | awk '{print $NF}'
    else
        printf ''
    fi
}

# ------------------------------------------------------------------------------
# Pure POSIX sh Version Comparison & Key-Value Config Helpers
# ------------------------------------------------------------------------------
normalize_ver() {
    _nv_v="${1:-}"
    _nv_v="${_nv_v#v}"
    _nv_v="${_nv_v#V}"
    printf '%s' "${_nv_v}"
}

# version_gt <a> <b> -> returns 0 if version a > version b
version_gt() {
    _vg_a=$(normalize_ver "${1:-0}")
    _vg_b=$(normalize_ver "${2:-0}")

    if [ "${_vg_a}" = "${_vg_b}" ] || [ -z "${_vg_a}" ]; then
        return 1
    fi
    if [ -z "${_vg_b}" ]; then
        return 0
    fi

    # Strip pre-release / build metadata for core numeric comparison
    _vg_ca="${_vg_a%%-*}"
    _vg_ca="${_vg_ca%%+*}"
    _vg_cb="${_vg_b%%-*}"
    _vg_cb="${_vg_cb%%+*}"

    _vg_idx=1
    while [ "${_vg_idx}" -le 4 ]; do
        _vg_pa=$(printf '%s' "${_vg_ca}" | cut -d. -f"${_vg_idx}")
        _vg_pb=$(printf '%s' "${_vg_cb}" | cut -d. -f"${_vg_idx}")
        case "${_vg_pa}" in ''|*[!0-9]*) _vg_pa=0 ;; esac
        case "${_vg_pb}" in ''|*[!0-9]*) _vg_pb=0 ;; esac
        if [ "${_vg_pa}" -gt "${_vg_pb}" ]; then
            return 0
        elif [ "${_vg_pa}" -lt "${_vg_pb}" ]; then
            return 1
        fi
        _vg_idx=$((_vg_idx + 1))
    done

    # Core X.Y.Z equal: handle sixfrp dev/nightly vs release
    # Note: in sixfrp normalizeVersion(), v2.0.2-dev+sha-xxx is built AFTER v2.0.2 tag,
    # whereas standard semver -rc/-beta is before release.
    if [ "${_vg_a}" != "${_vg_ca}" ] && [ "${_vg_b}" = "${_vg_cb}" ]; then
        case "${_vg_a}" in
            *-dev+sha-*) return 0 ;;
            *) return 1 ;;
        esac
    fi
    if [ "${_vg_a}" = "${_vg_ca}" ] && [ "${_vg_b}" != "${_vg_cb}" ]; then
        case "${_vg_b}" in
            *-dev+sha-*) return 1 ;;
            *) return 0 ;;
        esac
    fi
    return 1
}

# read_kv_file <file> <key>
# Safely extracts KEY=VALUE from .env or .metadata without sourcing in sh
read_kv_file() {
    _rkf_file="$1"
    _rkf_key="$2"
    if [ ! -r "${_rkf_file}" ]; then
        printf ''
        return 0
    fi
    awk -v k="${_rkf_key}" '
    {
        sub(/\r$/, "")
        line = $0
        sub(/^[ \t]+/, "", line)
        if (line == "" || substr(line, 1, 1) == "#") next
        sub(/^export[ \t]+/, "", line)
        eq = index(line, "=")
        if (eq <= 0) next
        ck = substr(line, 1, eq - 1)
        sub(/[ \t]+$/, "", ck)
        if (ck != k) next
        val = substr(line, eq + 1)
        sub(/^[ \t]+/, "", val)
        sub(/[ \t]+$/, "", val)
        len = length(val)
        if (len >= 2) {
            first = substr(val, 1, 1)
            last = substr(val, len, 1)
            if ((first == "\"" && last == "\"") || (first == "\047" && last == "\047")) {
                val = substr(val, 2, len - 2)
                if (first == "\"") {
                    gsub(/\\"/, "\"", val)
                    gsub(/\\\$/, "$", val)
                    gsub(/\\\\/, "\\", val)
                }
            }
        }
        printf "%s", val
        exit
    }
    ' "${_rkf_file}"
}

# format_env_val <raw_value>
# Formats value safely for BOTH Goravel gotenv.StrictParse AND systemd EnvironmentFile=
format_env_val() {
    _fev_v="${1:-}"
    if [ -z "${_fev_v}" ]; then
        printf ''
        return 0
    fi
    case "${_fev_v}" in
        *"'"*)
            # Contains single quote -> use double quotes and escape \, ", $
            _fev_esc=$(printf '%s' "${_fev_v}" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\$/\\$/g')
            printf '"%s"' "${_fev_esc}"
            ;;
        *' '*|*'	'*|*'"'*|*'$'*|*'#'*|*'\'*|*';'*|*'&'*|*'='*|*':'*)
            # Single-quoted literal: neither gotenv nor systemd expands $ inside single quotes
            printf "'%s'" "${_fev_v}"
            ;;
        *)
            printf '%s' "${_fev_v}"
            ;;
    esac
}

# ------------------------------------------------------------------------------
# Script Self-Update Check (inspired by frps-onekey shell_update)
# ------------------------------------------------------------------------------
check_shell_update() {
    if [ "${SKIP_SELF_UPDATE}" = "1" ] || [ "${ASSUME_YES}" = "1" ]; then
        return 0
    fi
    # Only offer in-place script self-update when invoked from an actual writable file
    if [ ! -f "$0" ] || [ ! -w "$0" ]; then
        return 0
    fi
    case "$0" in
        *sh|-*|/dev/*|"${BIN_DIR}/${CLI_NAME}"|"/usr/bin/${CLI_NAME}")
            return 0
            ;;
    esac
    if ! is_interactive; then
        return 0
    fi

    _csu_body=$(http_fetch_stdout "${SCRIPT_URL_CNB}" 2>/dev/null || http_fetch_stdout "${SCRIPT_URL_GITHUB}" 2>/dev/null || true)
    if [ -z "${_csu_body}" ]; then
        return 0
    fi

    _csu_remote_ver=$(printf '%s\n' "${_csu_body}" | awk -F'"' '/^SCRIPT_VERSION="/ {print $2; exit}')
    if [ -z "${_csu_remote_ver}" ]; then
        return 0
    fi

    if version_gt "${_csu_remote_ver}" "${SCRIPT_VERSION}"; then
        printf '\n'
        log_warn "发现新版安装脚本！(本地版本: ${SCRIPT_VERSION} -> 远端版本: ${_csu_remote_ver})"
        if prompt_yes_no "是否先更新当前安装脚本?" "n"; then
            _csu_tmp="${0}.tmp.$$"
            printf '%s\n' "${_csu_body}" > "${_csu_tmp}"
            if ! grep -q '^main "\$@"' "${_csu_tmp}" 2>/dev/null || ! /bin/sh -n "${_csu_tmp}" 2>/dev/null; then
                rm -f "${_csu_tmp}"
                log_warn "下载的新版脚本完整性校验未通过，保持当前版本继续运行。"
                return 0
            fi
            chmod 755 "${_csu_tmp}"
            mv -f "${_csu_tmp}" "$0"
            log_ok "脚本已更新至 v${_csu_remote_ver}，请重新运行: sh $0"
            exit 0
        fi
    fi
}

# ------------------------------------------------------------------------------
# Release Metadata Discovery (CNB summary.yml)
# ------------------------------------------------------------------------------
resolve_summary_url() {
    if [ -n "${FRPPC_SUMMARY_URL:-}" ]; then
        printf '%s' "${FRPPC_SUMMARY_URL}"
        return 0
    fi
    if [ "${CHANNEL}" = "nightly" ] || [ "${TARGET_VERSION}" = "nightly" ]; then
        printf '%s/-/releases/download/nightly/summary.yml' "${CNB_BASE_URL}"
    elif [ -n "${TARGET_VERSION}" ] && [ "${TARGET_VERSION}" != "latest" ]; then
        _rsu_tag="v$(normalize_ver "${TARGET_VERSION}")"
        printf '%s/-/releases/download/%s/summary.yml' "${CNB_BASE_URL}" "${_rsu_tag}"
    else
        printf '%s/-/releases/latest/download/summary.yml' "${CNB_BASE_URL}"
    fi
}

fetch_remote_release_info() {
    REMOTE_VERSION=""
    REMOTE_SHA256=""
    REMOTE_URL=""
    REMOTE_PUB_DATE=""

    _frri_sum_url=$(resolve_summary_url)
    _frri_content=$(http_fetch_stdout "${_frri_sum_url}" 2>/dev/null || true)
    if [ -z "${_frri_content}" ]; then
        return 1
    fi

    _frri_parsed=$(printf '%s\n' "${_frri_content}" | awk -v key="${PLATFORM_KEY}" '
    {
        sub(/\r$/, "")
    }
    /^version:/ {
        v = $0
        sub(/^version:[ \t]*"?/, "", v)
        sub(/"?[ \t]*$/, "", v)
        ver = v
    }
    /^pub_date:/ {
        p = $0
        sub(/^pub_date:[ \t]*"?/, "", p)
        sub(/"?[ \t]*$/, "", p)
        pub = p
    }
    $0 ~ "^  " key ":[ \t]*$" {
        in_key = 1
        next
    }
    in_key && /^  [a-zA-Z0-9_-]+:/ {
        in_key = 0
    }
    in_key && /^[ \t]+sha256:/ {
        s = $0
        sub(/^[ \t]+sha256:[ \t]*"?/, "", s)
        sub(/"?[ \t]*$/, "", s)
        sha = s
    }
    in_key && /^[ \t]+url:/ {
        u = $0
        sub(/^[ \t]+url:[ \t]*"?/, "", u)
        sub(/"?[ \t]*$/, "", u)
        url = u
    }
    END {
        if ((ver == "" || ver == "dev") && url ~ /\/releases\/download\/[^\/]+\//) {
            u2 = url
            sub(/^.*\/releases\/download\//, "", u2)
            sub(/\/.*$/, "", u2)
            if (u2 != "" && u2 != "nightly") {
                ver = u2
            }
        }
        sub(/^[vV]/, "", ver)
        printf "%s\n%s\n%s\n%s\n", ver, sha, url, pub
    }
    ')

    REMOTE_VERSION=$(printf '%s\n' "${_frri_parsed}" | sed -n '1p')
    REMOTE_SHA256=$(printf '%s\n' "${_frri_parsed}" | sed -n '2p')
    REMOTE_URL=$(printf '%s\n' "${_frri_parsed}" | sed -n '3p')
    REMOTE_PUB_DATE=$(printf '%s\n' "${_frri_parsed}" | sed -n '4p')

    if [ -z "${REMOTE_URL}" ]; then
        return 1
    fi
    return 0
}

load_local_install_info() {
    LOCAL_VERSION=""
    LOCAL_SHA256=""

    # If default INSTALL_DIR is not populated and user did not pass --install-dir explicitly,
    # check existing CLI wrapper for custom INSTALL_DIR
    if [ -z "${EXPLICIT_INSTALL_DIR}" ] && [ ! -r "${INSTALL_DIR}/.metadata" ] && [ "${INSTALL_DIR}" = "${DEFAULT_INSTALL_DIR}" ]; then
        _llii_cands="${BIN_DIR}/${CLI_NAME} ${ROOT_PREFIX}/usr/bin/${CLI_NAME}"
        if [ -z "${ROOT_PREFIX}" ] && ! is_root && [ "${ORIG_ACTION}" != "install" ]; then
            _llii_cands="${_llii_cands} ${HOME:-/.nonexistent}/.local/bin/${CLI_NAME}"
        fi
        for _llii_cli in ${_llii_cands}; do
            if [ -r "${_llii_cli}" ]; then
                _llii_cli_dir=$(awk -F'"' '/^INSTALL_DIR="/ {print $2; exit}' "${_llii_cli}" 2>/dev/null || true)
                if [ -n "${_llii_cli_dir}" ] && [ -d "${_llii_cli_dir}" ]; then
                    INSTALL_DIR="${_llii_cli_dir}"
                    _llii_bin_dir=$(awk -F'"' '/^BIN_DIR="/ {print $2; exit}' "${_llii_cli}" 2>/dev/null || true)
                    if [ -z "${EXPLICIT_BIN_DIR}" ] && [ -n "${_llii_bin_dir}" ] && [ "${BIN_DIR}" = "${DEFAULT_BIN_DIR}" ]; then
                        BIN_DIR="${_llii_bin_dir}"
                    fi
                    break
                fi
            fi
        done
    fi

    # Try metadata file first
    if [ -r "${INSTALL_DIR}/.metadata" ]; then
        LOCAL_VERSION=$(read_kv_file "${INSTALL_DIR}/.metadata" "INSTALLED_VERSION")
        LOCAL_SHA256=$(read_kv_file "${INSTALL_DIR}/.metadata" "INSTALLED_SHA256")
        _llii_dir=$(read_kv_file "${INSTALL_DIR}/.metadata" "INSTALL_DIR")
        if [ -n "${_llii_dir}" ] && [ "${INSTALL_DIR}" = "${DEFAULT_INSTALL_DIR}" ]; then
            INSTALL_DIR="${_llii_dir}"
        fi
    fi

    # Forward-compatible probe if future frppc binaries support --version
    if [ -z "${LOCAL_VERSION}" ] && [ -x "${INSTALL_DIR}/${PROGRAM_NAME}" ]; then
        _llii_bin_ver=$("${INSTALL_DIR}/${PROGRAM_NAME}" --version 2>/dev/null || true)
        if [ -n "${_llii_bin_ver}" ]; then
            LOCAL_VERSION=$(normalize_ver "${_llii_bin_ver}")
        fi
    fi
    LOCAL_VERSION=$(normalize_ver "${LOCAL_VERSION}")
}

is_installed() {
    [ -x "${INSTALL_DIR}/${PROGRAM_NAME}" ]
}

# ------------------------------------------------------------------------------
# Binary Download, SHA256 Verification & Atomic Replacement
# ------------------------------------------------------------------------------
download_and_install_binary() {
    _daib_url="$1"
    _daib_expected_sha="${2:-}"
    _daib_ver="${3:-unknown}"

    _daib_tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/frppc-install.XXXXXX" 2>/dev/null || {
        _d="${TMPDIR:-/tmp}/frppc-install.$$"
        mkdir -p "${_d}" && printf '%s' "${_d}"
    })

    _daib_archive="${_daib_tmp_dir}/${PROGRAM_NAME}.tar.gz"
    log_info "正在下载 ${PROGRAM_NAME} (${PLATFORM_KEY}): ${_daib_url}"
    if ! http_download "${_daib_url}" "${_daib_archive}"; then
        rm -rf "${_daib_tmp_dir}"
        die "下载失败: ${_daib_url}"
    fi

    if [ ! -s "${_daib_archive}" ]; then
        rm -rf "${_daib_tmp_dir}"
        die "下载的文件为空: ${_daib_archive}"
    fi

    _daib_actual_sha=$(compute_sha256 "${_daib_archive}")
    if [ -n "${_daib_expected_sha}" ] && [ -n "${_daib_actual_sha}" ]; then
        if [ "${_daib_actual_sha}" != "${_daib_expected_sha}" ]; then
            rm -rf "${_daib_tmp_dir}"
            die "SHA256 校验失败！期望: ${_daib_expected_sha}，实际: ${_daib_actual_sha}"
        fi
        log_ok "SHA256 校验通过 (${_daib_actual_sha})"
    fi

    _daib_extract_dir="${_daib_tmp_dir}/extract"
    mkdir -p "${_daib_extract_dir}"
    if ! tar -xzf "${_daib_archive}" -C "${_daib_extract_dir}"; then
        rm -rf "${_daib_tmp_dir}"
        die "解压归档失败: ${_daib_archive}"
    fi

    # Locate extracted frppc binary inside archive (e.g. frppc-linux-x64 or frppc)
    _daib_found_bin=""
    for _daib_cand in "${_daib_extract_dir}"/*; do
        if [ -f "${_daib_cand}" ]; then
            _daib_base=$(basename "${_daib_cand}")
            case "${_daib_base}" in
                .*|*.txt|*.md|*.yml|*.yaml) continue ;;
                *)
                    _daib_found_bin="${_daib_cand}"
                    break
                    ;;
            esac
        fi
    done

    if [ -z "${_daib_found_bin}" ] || [ ! -s "${_daib_found_bin}" ]; then
        rm -rf "${_daib_tmp_dir}"
        die "归档包中未找到可执行的 ${PROGRAM_NAME} 二进制文件"
    fi

    mkdir -p "${INSTALL_DIR}" "${INSTALL_DIR}/storage/logs"

    # Backup existing binary before atomic rename
    _daib_target="${INSTALL_DIR}/${PROGRAM_NAME}"
    if [ -f "${_daib_target}" ]; then
        cp -f "${_daib_target}" "${_daib_target}.bak" 2>/dev/null || true
    fi

    _daib_stage="${INSTALL_DIR}/.${PROGRAM_NAME}.new.$$"
    cp -f "${_daib_found_bin}" "${_daib_stage}"
    chmod 755 "${_daib_stage}"
    if [ "${FRPPC_ALLOW_NON_ROOT:-0}" != "1" ] && [ "$(id -u)" -eq 0 ]; then
        chown 0:0 "${_daib_stage}" 2>/dev/null || true
    fi
    mv -f "${_daib_stage}" "${_daib_target}"

    rm -rf "${_daib_tmp_dir}"

    LOCAL_VERSION=$(normalize_ver "${_daib_ver}")
    LOCAL_SHA256="${_daib_actual_sha:-${_daib_expected_sha}}"
    log_ok "${PROGRAM_NAME} 二进制已安装至 ${_daib_target}"
}

# ------------------------------------------------------------------------------
# Configuration (.env) & Metadata Writer
# ------------------------------------------------------------------------------
validate_mount_paths() {
    _vmp_in="${1:-}"
    _vmp_out=""
    # Normalize commas to spaces
    _vmp_norm=$(printf '%s' "${_vmp_in}" | tr ',' ' ')
    for _vmp_p in ${_vmp_norm}; do
        case "${_vmp_p}" in
            /*)
                # Reject whitespace/quotes/semicolons for safe unit generation
                case "${_vmp_p}" in
                    *'"'*|*"'"*|*';'*|*'&'*|*'|'*|*'`'*|*'$'*)
                        die "无效的磁盘挂载路径 (包含特殊字符): ${_vmp_p}"
                        ;;
                esac
                if [ -z "${_vmp_out}" ]; then
                    _vmp_out="${_vmp_p}"
                else
                    _vmp_out="${_vmp_out} ${_vmp_p}"
                fi
                ;;
            *)
                die "等待挂载的目标磁盘路径必须为绝对路径 (以 / 开头): ${_vmp_p}"
                ;;
        esac
    done
    printf '%s' "${_vmp_out}"
}

write_env_config() {
    _wec_id="$1"
    _wec_secret="$2"
    _wec_rpc="$3"
    _wec_remote_shell="$4"
    _wec_totp="$5"
    _wec_log_level="$6"
    _wec_sync_int="$7"

    _wec_cli="${BIN_DIR}/${CLI_NAME}"
    _wec_restart_cmd="${_wec_cli} restart"
    _wec_upgrade_cmd="${_wec_cli} upgrade --url {{url}} -y"

    mkdir -p "${INSTALL_DIR}" "${INSTALL_DIR}/storage/logs"
    _wec_file="${INSTALL_DIR}/.env"
    _wec_tmp="${_wec_file}.tmp.$$"

    umask_old=$(umask)
    umask 077
    cat <<EOF > "${_wec_tmp}"
# sixfrp Client (frppc) Configuration
# Generated by install-frppc.sh

FRPPC_APP_NAME=Goravel
FRPPC_APP_ENV=production
FRPPC_APP_DEBUG=false
FRPPC_APP_KEY=

LOG_CHANNEL=stack
LOG_LEVEL=$(format_env_val "${_wec_log_level}")

FRPPC_ENABLED=true
FRPPC_ID=$(format_env_val "${_wec_id}")
FRPPC_SECRET=$(format_env_val "${_wec_secret}")
FRPPC_RPC_URL=$(format_env_val "${_wec_rpc}")
FRPPC_SYNC_INTERVAL_SECONDS=$(format_env_val "${_wec_sync_int}")

FRPPC_FEATURES_ENABLE_REMOTE_SHELL=$(format_env_val "${_wec_remote_shell}")
FRPPC_FEATURES_TOTP_SECRET=$(format_env_val "${_wec_totp}")

FRPPC_RESTART_COMMAND=$(format_env_val "${_wec_restart_cmd}")
FRPPC_UPGRADE_COMMAND=$(format_env_val "${_wec_upgrade_cmd}")
EOF
    umask "${umask_old}"

    chmod 600 "${_wec_tmp}"
    if [ "${FRPPC_ALLOW_NON_ROOT:-0}" != "1" ] && [ "$(id -u)" -eq 0 ]; then
        chown 0:0 "${_wec_tmp}" 2>/dev/null || true
    fi
    mv -f "${_wec_tmp}" "${_wec_file}"
    log_ok "配置文件已写入: ${_wec_file} (权限 0600)"
}

write_metadata() {
    _wm_wait="${1:-}"
    mkdir -p "${INSTALL_DIR}"
    _wm_file="${INSTALL_DIR}/.metadata"
    cat <<EOF > "${_wm_file}"
INSTALLED_VERSION=$(format_env_val "${LOCAL_VERSION}")
INSTALLED_SHA256=$(format_env_val "${LOCAL_SHA256}")
PLATFORM_KEY=$(format_env_val "${PLATFORM_KEY}")
OS_NAME=$(format_env_val "${OS_NAME}")
ARCH_NAME=$(format_env_val "${ARCH_NAME}")
INSTALL_DIR=$(format_env_val "${INSTALL_DIR}")
BIN_DIR=$(format_env_val "${BIN_DIR}")
EXPLICIT_INSTALL_DIR=$(format_env_val "${EXPLICIT_INSTALL_DIR}")
EXPLICIT_BIN_DIR=$(format_env_val "${EXPLICIT_BIN_DIR}")
EXPLICIT_WAIT_MOUNTS=$(format_env_val "${EXPLICIT_WAIT_MOUNTS}")
SERVICE_MANAGER=$(format_env_val "${SVC_MGR}")
WAIT_MOUNTS=$(format_env_val "${_wm_wait}")
CHANNEL=$(format_env_val "${CHANNEL}")
SCRIPT_VERSION=$(format_env_val "${SCRIPT_VERSION}")
EOF
    chmod 644 "${_wm_file}"
}

# ------------------------------------------------------------------------------
# CLI Command-Line Tool Installation (/usr/local/bin/frppc-cmd + frppc symlink)
# Note: Management CLI is named 'frppc-cmd' so it never collides with the
#       'frppc' Go binary!
# ------------------------------------------------------------------------------
install_cli_tool() {
    mkdir -p "${INSTALL_DIR}" "${BIN_DIR}"

    # Save full controller script inside INSTALL_DIR/install-frppc.sh
    _ict_ctl="${INSTALL_DIR}/${CTL_FILENAME}"
    if [ -f "$0" ] && [ -r "$0" ] && grep -q 'sixfrp Client (frppc)' "$0" 2>/dev/null; then
        _ict_self_real=$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")
        _ict_ctl_real=$(cd "${INSTALL_DIR}" 2>/dev/null && pwd)/"${CTL_FILENAME}"
        if [ "${_ict_self_real}" != "${_ict_ctl_real}" ]; then
            cp -f "$0" "${_ict_ctl}"
        fi
    fi
    if [ ! -s "${_ict_ctl}" ]; then
        # Piped execution (curl | sh): fetch fresh copy of install-frppc.sh
        _ict_remote=$(http_fetch_stdout "${SCRIPT_URL_CNB}" 2>/dev/null || http_fetch_stdout "${SCRIPT_URL_GITHUB}" 2>/dev/null || true)
        if [ -n "${_ict_remote}" ] && printf '%s\n' "${_ict_remote}" | grep -q '^main "\$@"'; then
            printf '%s\n' "${_ict_remote}" > "${_ict_ctl}"
        fi
    fi
    if [ -f "${_ict_ctl}" ]; then
        chmod 755 "${_ict_ctl}"
    fi

    # Generate pure POSIX sh CLI management command at ${BIN_DIR}/frppc-cmd
    _ict_cli="${BIN_DIR}/${CLI_NAME}"
    _ict_tmp="${_ict_cli}.tmp.$$"
    cat <<EOF > "${_ict_tmp}"
#!/bin/sh
# sixfrp Client Management CLI (${CLI_NAME}) - pure POSIX sh
# Distinct from '${PROGRAM_NAME}' binary to avoid name collision.
set -u

INSTALL_DIR="${INSTALL_DIR}"
BIN_DIR="${BIN_DIR}"
REAL_BIN="\${INSTALL_DIR}/${PROGRAM_NAME}"
CTL_SCRIPT="\${INSTALL_DIR}/${CTL_FILENAME}"

cmd="\${1:-}"

case "\${cmd}" in
    install|start|stop|restart|status|enable|disable|info|config|logs|log|update|upgrade|check-update|uninstall|version|help)
        if [ -x "\${CTL_SCRIPT}" ]; then
            FRPPC_INSTALL_DIR="\${INSTALL_DIR}" FRPPC_BIN_DIR="\${BIN_DIR}" exec /bin/sh "\${CTL_SCRIPT}" "\$@"
        fi
        printf 'Error: controller script not found at %s\n' "\${CTL_SCRIPT}" >&2
        exit 1
        ;;
    -v|--version)
        if [ -x "\${CTL_SCRIPT}" ]; then
            FRPPC_INSTALL_DIR="\${INSTALL_DIR}" FRPPC_BIN_DIR="\${BIN_DIR}" exec /bin/sh "\${CTL_SCRIPT}" version
        fi
        exit 1
        ;;
    -h|--help|"")
        if [ -x "\${CTL_SCRIPT}" ]; then
            FRPPC_INSTALL_DIR="\${INSTALL_DIR}" FRPPC_BIN_DIR="\${BIN_DIR}" exec /bin/sh "\${CTL_SCRIPT}" help
        fi
        exit 0
        ;;
    run)
        shift
        if [ \$# -eq 0 ]; then
            cd "\${INSTALL_DIR}" || exit 1
        fi
        exec "\${REAL_BIN}" "\$@"
        ;;
    *)
        printf 'Unknown command: %s\n' "\${cmd}" >&2
        if [ -x "\${CTL_SCRIPT}" ]; then
            FRPPC_INSTALL_DIR="\${INSTALL_DIR}" FRPPC_BIN_DIR="\${BIN_DIR}" /bin/sh "\${CTL_SCRIPT}" help >&2
        fi
        exit 1
        ;;
esac
EOF
    chmod 755 "${_ict_tmp}"
    mv -f "${_ict_tmp}" "${_ict_cli}"
    log_ok "命令行管理工具已安装: ${_ict_cli}"

    # Expose raw 'frppc' binary symlink in BIN_DIR without overwriting any unmanaged file
    _ict_bin_link="${BIN_DIR}/${PROGRAM_NAME}"
    if [ "${_ict_bin_link}" != "${INSTALL_DIR}/${PROGRAM_NAME}" ]; then
        if [ ! -e "${_ict_bin_link}" ] || [ -L "${_ict_bin_link}" ]; then
            ln -sf "${INSTALL_DIR}/${PROGRAM_NAME}" "${_ict_bin_link}" 2>/dev/null || true
            log_ok "二进制软链已创建: ${_ict_bin_link} -> ${INSTALL_DIR}/${PROGRAM_NAME}"
        fi
    fi

    # On Linux / OpenWrt (where /usr/local/bin may not be in default PATH or sudo secure_path),
    # also symlink into /usr/bin when installing system-wide and /usr/bin is writable.
    if [ "${OS_NAME}" = "linux" ] && [ "${SVC_MGR}" != "none" ]; then
        _ict_usr_ctl="${ROOT_PREFIX}/usr/bin/${CLI_NAME}"
        if [ "${_ict_cli}" != "${_ict_usr_ctl}" ] && [ -d "${ROOT_PREFIX}/usr/bin" ] && [ -w "${ROOT_PREFIX}/usr/bin" ]; then
            if [ ! -e "${_ict_usr_ctl}" ] || [ -L "${_ict_usr_ctl}" ]; then
                ln -sf "${_ict_cli}" "${_ict_usr_ctl}" 2>/dev/null || true
            fi
        fi
        _ict_usr_bin="${ROOT_PREFIX}/usr/bin/${PROGRAM_NAME}"
        if [ "${INSTALL_DIR}/${PROGRAM_NAME}" != "${_ict_usr_bin}" ] && [ -d "${ROOT_PREFIX}/usr/bin" ] && [ -w "${ROOT_PREFIX}/usr/bin" ]; then
            if [ ! -e "${_ict_usr_bin}" ] || [ -L "${_ict_usr_bin}" ]; then
                ln -sf "${INSTALL_DIR}/${PROGRAM_NAME}" "${_ict_usr_bin}" 2>/dev/null || true
            fi
        fi
    fi
}

# ------------------------------------------------------------------------------
# System Service Generators (systemd / init.d / OpenRC / procd / launchd / BSD)
# ------------------------------------------------------------------------------
install_wait_helper() {
    _iwh_wait_mounts="${1:-}"
    _iwh_script="${INSTALL_DIR}/wait-ready.sh"
    cat <<EOF > "${_iwh_script}"
#!/bin/sh
# Wait for target disk(s) and network readiness before starting frppc
set -u

INSTALL_DIR="${INSTALL_DIR}"
WAIT_MOUNTS="${_iwh_wait_mounts}"

# 1. Wait for target disk paths & mountpoints
for _p in "\${INSTALL_DIR}" \${WAIT_MOUNTS}; do
    _i=0
    while [ ! -e "\${_p}" ] && [ "\${_i}" -lt 60 ]; do
        sleep 1
        _i=\$((_i + 1))
    done
    if [ ! -e "\${_p}" ]; then
        printf 'Target disk path not ready: %s\n' "\${_p}" >&2
        exit 1
    fi
    if [ -r /etc/fstab ] && command -v mountpoint >/dev/null 2>&1; then
        if awk -v mp="\${_p}" '\$1 !~ /^#/ && \$2 == mp { found=1 } END { exit !found }' /etc/fstab 2>/dev/null; then
            _i=0
            while ! mountpoint -q "\${_p}" 2>/dev/null && [ "\${_i}" -lt 60 ]; do
                sleep 1
                _i=\$((_i + 1))
            done
        fi
    fi
done

_i=0
while [ ! -x "\${INSTALL_DIR}/frppc" ] && [ "\${_i}" -lt 60 ]; do
    sleep 1
    _i=\$((_i + 1))
done
if [ ! -x "\${INSTALL_DIR}/frppc" ]; then
    printf 'frppc binary not ready at %s/frppc\n' "\${INSTALL_DIR}" >&2
    exit 1
fi

# 2. Wait for network routing table readiness (best-effort up to 30s)
if [ -r /proc/net/route ]; then
    _i=0
    while [ "\$(wc -l </proc/net/route 2>/dev/null || printf '2')" -le 1 ] && [ "\${_i}" -lt 30 ]; do
        if [ -r /proc/net/if_inet6 ] && grep -qv ' lo\$' /proc/net/if_inet6 2>/dev/null; then
            break
        fi
        sleep 1
        _i=\$((_i + 1))
    done
elif command -v route >/dev/null 2>&1; then
    _i=0
    while ! route -n get default >/dev/null 2>&1 && ! route -n 2>/dev/null | grep -q '^0\.0\.0\.0' && [ "\${_i}" -lt 15 ]; do
        sleep 1
        _i=\$((_i + 1))
    done
fi

exit 0
EOF
    chmod 755 "${_iwh_script}"
}

install_systemd_service() {
    _iss_wait_mounts="${1:-}"
    _iss_mounts="${INSTALL_DIR}"
    if [ -n "${_iss_wait_mounts}" ]; then
        _iss_mounts="${INSTALL_DIR} ${_iss_wait_mounts}"
    fi

    _iss_dir="${ROOT_PREFIX}/etc/systemd/system"
    mkdir -p "${_iss_dir}"
    _iss_unit="${_iss_dir}/${SERVICE_NAME}.service"

    # Inline /bin/sh ExecStartPre guarantees waiting even if INSTALL_DIR itself
    # sits on a late-mounted disk before wait-ready.sh becomes visible.
    # Note: In systemd unit files, literal '$' for /bin/sh must be written '$$'
    # and '%' specifiers must be avoided so systemd does not expand them.
    cat <<EOF > "${_iss_unit}"
[Unit]
Description=sixfrp Client Service (${PROGRAM_NAME})
Documentation=https://sixfrp.com/
DefaultDependencies=yes
Wants=network-online.target
After=local-fs.target remote-fs.target zfs-mount.service network.target network-online.target nss-lookup.target
RequiresMountsFor=${_iss_mounts}
StartLimitIntervalSec=0

[Service]
Type=simple
User=root
WorkingDirectory=${INSTALL_DIR}
EnvironmentFile=-${INSTALL_DIR}/.env
ExecStartPre=/bin/sh -c 'for p in ${_iss_mounts}; do i=0; while [ ! -e "\$\$p" ] && [ "\$\$i" -lt 60 ]; do sleep 1; i=\$\$((i + 1)); done; [ -e "\$\$p" ] || { echo "Target disk path not ready: \$\$p" >&2; exit 1; }; if [ -r /etc/fstab ] && command -v mountpoint >/dev/null 2>&1 && grep -Eq "^[^#]*[[:space:]]\$\$p[[:space:]]" /etc/fstab 2>/dev/null; then i=0; while ! mountpoint -q "\$\$p" 2>/dev/null && [ "\$\$i" -lt 60 ]; do sleep 1; i=\$\$((i + 1)); done; mountpoint -q "\$\$p" 2>/dev/null || { echo "Target mountpoint not mounted: \$\$p" >&2; exit 1; }; fi; done; i=0; while [ ! -x "${INSTALL_DIR}/${PROGRAM_NAME}" ] && [ "\$\$i" -lt 60 ]; do sleep 1; i=\$\$((i + 1)); done; [ -x "${INSTALL_DIR}/${PROGRAM_NAME}" ] || exit 1; if [ -r /proc/net/route ]; then i=0; while [ "\$\$(wc -l </proc/net/route 2>/dev/null || echo 2)" -le 1 ] && [ "\$\$i" -lt 30 ]; do if [ -r /proc/net/if_inet6 ] && grep -qv " lo\$\$" /proc/net/if_inet6 2>/dev/null; then break; fi; sleep 1; i=\$\$((i + 1)); done; fi'
ExecStart=${INSTALL_DIR}/${PROGRAM_NAME}
Restart=always
RestartSec=5
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
    chmod 644 "${_iss_unit}"

    if [ -z "${ROOT_PREFIX}" ] && command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload
        systemctl enable "${SERVICE_NAME}.service" >/dev/null 2>&1 || systemctl enable "${SERVICE_NAME}"
    fi
    log_ok "已安装 root systemd 服务: ${_iss_unit} (等待网络与目标磁盘挂载)"
}

install_initd_service() {
    _iis_wait_mounts="${1:-}"
    install_wait_helper "${_iis_wait_mounts}"

    _iis_dir="${ROOT_PREFIX}/etc/init.d"
    mkdir -p "${_iis_dir}"
    _iis_file="${_iis_dir}/${SERVICE_NAME}"
    _iis_pid_dir="${ROOT_PREFIX}/var/run"
    if [ -z "${ROOT_PREFIX}" ] && [ -d "/run" ]; then
        _iis_pid_dir="/run"
    fi

    cat <<EOF > "${_iis_file}"
#!/bin/sh
# chkconfig: 2345 90 10
# description: sixfrp client service (${PROGRAM_NAME})
### BEGIN INIT INFO
# Provides:          ${SERVICE_NAME}
# Required-Start:    \$local_fs \$remote_fs \$network \$named \$syslog
# Required-Stop:     \$local_fs \$remote_fs \$network \$syslog
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: sixfrp client service (${PROGRAM_NAME})
# Description:       Manages the sixfrp client daemon (${PROGRAM_NAME})
### END INIT INFO

set -u

PATH="\${PATH:+\${PATH}:}/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin"
export PATH

NAME="${SERVICE_NAME}"
INSTALL_DIR="${INSTALL_DIR}"
DAEMON="\${INSTALL_DIR}/${PROGRAM_NAME}"
WAIT_HELPER="\${INSTALL_DIR}/wait-ready.sh"
CTL_SCRIPT="\${INSTALL_DIR}/${CTL_FILENAME}"
PIDFILE="${_iis_pid_dir}/${SERVICE_NAME}.pid"
LOG_DIR="\${INSTALL_DIR}/storage/logs"
DAEMON_LOG="\${LOG_DIR}/${PROGRAM_NAME}-daemon.log"

is_running_pid() {
    _p="\${1:-}"
    if [ -z "\${_p}" ]; then
        return 1
    fi
    case "\${_p}" in
        *[!0-9]*) return 1 ;;
    esac
    # Non-root kill -0 against a root-owned process returns EPERM, so also check /proc or ps -p
    if [ ! -d "/proc/\${_p}" ] && ! kill -0 "\${_p}" 2>/dev/null && ! ps -p "\${_p}" >/dev/null 2>&1; then
        return 1
    fi
    if [ -r "/proc/\${_p}/cmdline" ]; then
        _cmd0=\$(tr '\000' '\n' <"/proc/\${_p}/cmdline" 2>/dev/null | head -n 1 || true)
        if [ -n "\${_cmd0}" ]; then
            [ "\${_cmd0}" = "\${DAEMON}" ]
            return \$?
        fi
    fi
    return 0
}

get_pid() {
    if [ -r "\${PIDFILE}" ]; then
        _gp_pid=\$(tr -d ' \t\r\n' <"\${PIDFILE}" 2>/dev/null || true)
        if is_running_pid "\${_gp_pid}"; then
            printf '%s' "\${_gp_pid}"
            return 0
        fi
    fi
    _gp_ps=\$(ps -eo pid=,args= 2>/dev/null | awk -v bin="\${DAEMON}" '\$2 == bin {print \$1; exit}')
    if [ -z "\${_gp_ps}" ]; then
        _gp_ps=\$(ps ww 2>/dev/null | awk -v bin="\${DAEMON}" '\$1 ~ /^[0-9]+\$/ && \$5 == bin {print \$1; exit}')
    fi
    if [ -z "\${_gp_ps}" ]; then
        _gp_ps=\$(ps w 2>/dev/null | awk -v bin="\${DAEMON}" '\$1 ~ /^[0-9]+\$/ && \$5 == bin {print \$1; exit}')
    fi
    if is_running_pid "\${_gp_ps}"; then
        printf '%s' "\${_gp_ps}"
        return 0
    fi
    return 1
}

require_init_root() {
    if [ "\${FRPPC_ALLOW_NON_ROOT:-0}" = "1" ] || [ "\${FRPPC_FAKE_ROOT:-0}" = "1" ] || [ "\$(id -u)" -eq 0 ]; then
        return 0
    fi
    if [ -x "\${CTL_SCRIPT}" ]; then
        FRPPC_INSTALL_DIR="\${INSTALL_DIR}" exec /bin/sh "\${CTL_SCRIPT}" "\$1"
    fi
    printf 'Operation %s requires root privileges.\n' "\$1" >&2
    exit 1
}

do_start() {
    require_init_root start
    _pid=\$(get_pid || true)
    if [ -n "\${_pid}" ]; then
        printf '%s (pid %s) 已在运行中。\n' "\${NAME}" "\${_pid}"
        return 0
    fi
    if [ -x "\${WAIT_HELPER}" ]; then
        "\${WAIT_HELPER}" || return 1
    fi
    if [ ! -x "\${DAEMON}" ]; then
        printf '未找到可执行文件: %s\n' "\${DAEMON}" >&2
        return 1
    fi
    if [ ! -r "\${INSTALL_DIR}/.env" ]; then
        printf '未找到配置文件: %s/.env\n' "\${INSTALL_DIR}" >&2
        return 1
    fi
    mkdir -p "\${LOG_DIR}" "\$(dirname "\${PIDFILE}")"
    printf '正在启动 %s ...' "\${NAME}"
    cd "\${INSTALL_DIR}" || return 1
    if command -v nohup >/dev/null 2>&1; then
        nohup "\${DAEMON}" >>"\${DAEMON_LOG}" 2>&1 </dev/null &
    else
        ( trap '' HUP; exec "\${DAEMON}" ) >>"\${DAEMON_LOG}" 2>&1 </dev/null &
    fi
    _new_pid=\$!
    printf '%s\n' "\${_new_pid}" > "\${PIDFILE}"
    chmod 644 "\${PIDFILE}" 2>/dev/null || true
    sleep 1
    if ! is_running_pid "\${_new_pid}"; then
        printf ' 失败！\n'
        rm -f "\${PIDFILE}"
        if [ -s "\${DAEMON_LOG}" ]; then
            tail -n 20 "\${DAEMON_LOG}" >&2
        fi
        return 1
    fi
    printf ' 完成 (pid %s)\n' "\${_new_pid}"
    return 0
}

do_stop() {
    require_init_root stop
    _pid=\$(get_pid || true)
    if [ -z "\${_pid}" ]; then
        printf '%s 未在运行。\n' "\${NAME}"
        rm -f "\${PIDFILE}"
        return 0
    fi
    printf '正在停止 %s (pid %s) ...' "\${NAME}" "\${_pid}"
    kill "\${_pid}" 2>/dev/null || true
    _i=0
    while is_running_pid "\${_pid}" && [ "\${_i}" -lt 15 ]; do
        sleep 1
        _i=\$((_i + 1))
    done
    if is_running_pid "\${_pid}"; then
        kill -9 "\${_pid}" 2>/dev/null || true
        sleep 1
    fi
    rm -f "\${PIDFILE}"
    printf ' 完成\n'
    return 0
}

do_status() {
    _pid=\$(get_pid || true)
    if [ -n "\${_pid}" ]; then
        printf '%s (pid %s) 正在运行。\n' "\${NAME}" "\${_pid}"
        return 0
    fi
    printf '%s 已停止。\n' "\${NAME}"
    return 3
}

case "\${1:-}" in
    start)   do_start ;;
    stop)    do_stop ;;
    restart|reload|force-reload)
        require_init_root restart
        do_stop
        sleep 1
        do_start
        ;;
    status)  do_status ;;
    info|config|version|logs)
        if [ -x "\${CTL_SCRIPT}" ]; then
            exec /bin/sh "\${CTL_SCRIPT}" "\$@"
        fi
        printf 'Controller script not found: %s\n' "\${CTL_SCRIPT}" >&2
        exit 1
        ;;
    *)
        printf 'Usage: %s {start|stop|restart|status|info|config|version|logs}\n' "\$0"
        exit 1
        ;;
esac
EOF
    chmod 755 "${_iis_file}"

    if [ -z "${ROOT_PREFIX}" ]; then
        if command -v chkconfig >/dev/null 2>&1; then
            chkconfig --add "${SERVICE_NAME}" >/dev/null 2>&1 || true
            chkconfig "${SERVICE_NAME}" on >/dev/null 2>&1 || true
        elif command -v update-rc.d >/dev/null 2>&1; then
            update-rc.d "${SERVICE_NAME}" defaults >/dev/null 2>&1 || true
        fi
    fi
    log_ok "已安装 init.d 服务: ${_iis_file}"
}

install_openrc_service() {
    _ios_wait_mounts="${1:-}"
    install_wait_helper "${_ios_wait_mounts}"

    _ios_dir="${ROOT_PREFIX}/etc/init.d"
    mkdir -p "${_ios_dir}"
    _ios_file="${_ios_dir}/${SERVICE_NAME}"

    cat <<EOF > "${_ios_file}"
#!/sbin/openrc-run
# sixfrp Client Service (${PROGRAM_NAME}) for OpenRC

name="${SERVICE_NAME}"
description="sixfrp Client Service (${PROGRAM_NAME})"
command="${INSTALL_DIR}/${PROGRAM_NAME}"
directory="${INSTALL_DIR}"
command_background="yes"
pidfile="/run/${SERVICE_NAME}.pid"
output_log="${INSTALL_DIR}/storage/logs/${PROGRAM_NAME}-daemon.log"
error_log="${INSTALL_DIR}/storage/logs/${PROGRAM_NAME}-daemon.log"

depend() {
    need net localmount
    after network-online firewall bootmisc
}

start_pre() {
    checkpath --directory --mode 0755 "${INSTALL_DIR}/storage/logs"
    if [ -x "${INSTALL_DIR}/wait-ready.sh" ]; then
        "${INSTALL_DIR}/wait-ready.sh" || return 1
    fi
}
EOF
    chmod 755 "${_ios_file}"

    if [ -z "${ROOT_PREFIX}" ] && command -v rc-update >/dev/null 2>&1; then
        rc-update add "${SERVICE_NAME}" default >/dev/null 2>&1 || true
    fi
    log_ok "已安装 OpenRC init.d 服务: ${_ios_file}"
}

install_procd_service() {
    _ips_wait_mounts="${1:-}"
    install_wait_helper "${_ips_wait_mounts}"

    _ips_dir="${ROOT_PREFIX}/etc/init.d"
    mkdir -p "${_ips_dir}"
    _ips_file="${_ips_dir}/${SERVICE_NAME}"

    cat <<EOF > "${_ips_file}"
#!/bin/sh /etc/rc.common
# sixfrp Client Service (${PROGRAM_NAME}) for OpenWrt procd
# Autostart registered via '/etc/init.d/${SERVICE_NAME} enable' -> /etc/rc.d/S99${SERVICE_NAME}

START=99
STOP=10
USE_PROCD=1

start_service() {
    if [ -x "${INSTALL_DIR}/wait-ready.sh" ]; then
        "${INSTALL_DIR}/wait-ready.sh" || return 1
    fi
    procd_open_instance "${SERVICE_NAME}"
    procd_set_param command /bin/sh -c 'cd "${INSTALL_DIR}" && exec "${INSTALL_DIR}/${PROGRAM_NAME}"'
    procd_set_param file "${INSTALL_DIR}/.env"
    procd_set_param respawn 3600 5 0
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_set_param limits nofile="1048576 1048576"
    procd_close_instance
}
EOF
    chmod 755 "${_ips_file}"

    if [ -z "${ROOT_PREFIX}" ]; then
        "${_ips_file}" enable >/dev/null 2>&1 || true
    fi
    log_ok "已安装 OpenWrt procd 自启服务: ${_ips_file} (/etc/rc.d/S99${SERVICE_NAME})"
}

install_launchd_service() {
    _ils_wait_mounts="${1:-}"
    install_wait_helper "${_ils_wait_mounts}"

    _ils_run="${INSTALL_DIR}/launchd-run.sh"
    cat <<EOF > "${_ils_run}"
#!/bin/sh
set -u
if [ -x "${INSTALL_DIR}/wait-ready.sh" ]; then
    "${INSTALL_DIR}/wait-ready.sh" || exit 1
fi
cd "${INSTALL_DIR}" || exit 1
exec "${INSTALL_DIR}/${PROGRAM_NAME}"
EOF
    chmod 755 "${_ils_run}"

    _ils_dir="${ROOT_PREFIX}/Library/LaunchDaemons"
    mkdir -p "${_ils_dir}"
    _ils_plist="${_ils_dir}/com.sixfrp.${SERVICE_NAME}.plist"

    cat <<EOF > "${_ils_plist}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.sixfrp.${SERVICE_NAME}</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/sh</string>
        <string>${_ils_run}</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${INSTALL_DIR}</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>5</integer>
    <key>StandardOutPath</key>
    <string>${INSTALL_DIR}/storage/logs/${PROGRAM_NAME}-daemon.log</string>
    <key>StandardErrorPath</key>
    <string>${INSTALL_DIR}/storage/logs/${PROGRAM_NAME}-daemon.log</string>
</dict>
</plist>
EOF
    chmod 644 "${_ils_plist}"
    log_ok "已安装 macOS LaunchDaemon 服务: ${_ils_plist}"
}

install_freebsd_rcd_service() {
    _ifrs_wait_mounts="${1:-}"
    install_wait_helper "${_ifrs_wait_mounts}"

    _ifrs_dir="${ROOT_PREFIX}/usr/local/etc/rc.d"
    mkdir -p "${_ifrs_dir}"
    _ifrs_file="${_ifrs_dir}/${SERVICE_NAME}"

    cat <<EOF > "${_ifrs_file}"
#!/bin/sh
# PROVIDE: ${SERVICE_NAME}
# REQUIRE: FILESYSTEMS NETWORKING DAEMON
# KEYWORD: shutdown

. /etc/rc.subr

name="${SERVICE_NAME}"
rcvar="${SERVICE_NAME}_enable"
load_rc_config \$name

: \${${SERVICE_NAME}_enable:="NO"}
: \${${SERVICE_NAME}_chdir:="${INSTALL_DIR}"}

pidfile="/var/run/\${name}.pid"
procname="/usr/sbin/daemon"
command="/usr/sbin/daemon"
command_args="-f -r -P \${pidfile} ${INSTALL_DIR}/${PROGRAM_NAME}"
start_precmd="${SERVICE_NAME}_prestart"

${SERVICE_NAME}_prestart() {
    if [ -x "${INSTALL_DIR}/wait-ready.sh" ]; then
        "${INSTALL_DIR}/wait-ready.sh" || return 1
    fi
    cd "${INSTALL_DIR}" || return 1
}

run_rc_command "\$1"
EOF
    chmod 755 "${_ifrs_file}"

    if [ -z "${ROOT_PREFIX}" ] && command -v sysrc >/dev/null 2>&1; then
        sysrc "${SERVICE_NAME}_enable=YES" >/dev/null 2>&1 || true
    else
        mkdir -p "${ROOT_PREFIX}/etc/rc.conf.d"
        printf '%s_enable="YES"\n' "${SERVICE_NAME}" > "${ROOT_PREFIX}/etc/rc.conf.d/${SERVICE_NAME}"
    fi
    log_ok "已安装 FreeBSD rc.d 服务: ${_ifrs_file}"
}

install_openbsd_rcd_service() {
    _iors_wait_mounts="${1:-}"
    install_wait_helper "${_iors_wait_mounts}"

    _iors_dir="${ROOT_PREFIX}/etc/rc.d"
    mkdir -p "${_iors_dir}"
    _iors_file="${_iors_dir}/${SERVICE_NAME}"

    cat <<EOF > "${_iors_file}"
#!/bin/sh

daemon="${INSTALL_DIR}/${PROGRAM_NAME}"

. /etc/rc.d/rc.subr

rc_bg=YES
rc_reload=NO

rc_pre() {
    if [ -x "${INSTALL_DIR}/wait-ready.sh" ]; then
        "${INSTALL_DIR}/wait-ready.sh" || return 1
    fi
}

rc_start() {
    rc_exec "cd ${INSTALL_DIR} && exec \${daemon} \${daemon_flags}"
}

rc_cmd \$1
EOF
    chmod 755 "${_iors_file}"

    if [ -z "${ROOT_PREFIX}" ] && command -v rcctl >/dev/null 2>&1; then
        rcctl enable "${SERVICE_NAME}" >/dev/null 2>&1 || true
    fi
    log_ok "已安装 OpenBSD rc.d 服务: ${_iors_file}"
}

install_system_service() {
    _iss_wait="${1:-}"
    case "${SVC_MGR}" in
        systemd)     install_systemd_service "${_iss_wait}" ;;
        initd)       install_initd_service "${_iss_wait}" ;;
        openrc)      install_openrc_service "${_iss_wait}" ;;
        procd)       install_procd_service "${_iss_wait}" ;;
        launchd)     install_launchd_service "${_iss_wait}" ;;
        freebsd-rcd) install_freebsd_rcd_service "${_iss_wait}" ;;
        openbsd-rcd) install_openbsd_rcd_service "${_iss_wait}" ;;
        none)        log_warn "服务管理器设为 none，跳过系统服务注册。" ;;
        *)           die "不支持的服务管理器类型: ${SVC_MGR}" ;;
    esac
}

# ------------------------------------------------------------------------------
# Unified Service Lifecycle Control (start / stop / restart / status / enable / disable)
# ------------------------------------------------------------------------------
svc_control() {
    _sc_act="$1"
    case "${SVC_MGR}" in
        systemd)
            case "${_sc_act}" in
                start)   systemctl start "${SERVICE_NAME}.service" ;;
                stop)    systemctl stop "${SERVICE_NAME}.service" ;;
                restart) systemctl restart "${SERVICE_NAME}.service" ;;
                status)  systemctl --no-pager -l status "${SERVICE_NAME}.service" ;;
                enable)  systemctl enable "${SERVICE_NAME}.service" ;;
                disable) systemctl disable "${SERVICE_NAME}.service" ;;
                is-active) systemctl is-active --quiet "${SERVICE_NAME}.service" ;;
            esac
            ;;
        initd)
            _sc_init="${ROOT_PREFIX}/etc/init.d/${SERVICE_NAME}"
            case "${_sc_act}" in
                start|stop|restart|status)
                    "${_sc_init}" "${_sc_act}"
                    ;;
                enable)
                    if command -v chkconfig >/dev/null 2>&1; then
                        chkconfig --add "${SERVICE_NAME}" && chkconfig "${SERVICE_NAME}" on
                    elif command -v update-rc.d >/dev/null 2>&1; then
                        update-rc.d "${SERVICE_NAME}" defaults
                    fi
                    ;;
                disable)
                    if command -v chkconfig >/dev/null 2>&1; then
                        chkconfig "${SERVICE_NAME}" off
                    elif command -v update-rc.d >/dev/null 2>&1; then
                        update-rc.d -f "${SERVICE_NAME}" remove
                    fi
                    ;;
                is-active)
                    "${_sc_init}" status >/dev/null 2>&1
                    ;;
            esac
            ;;
        openrc)
            case "${_sc_act}" in
                start|stop|restart|status) rc-service "${SERVICE_NAME}" "${_sc_act}" ;;
                enable)  rc-update add "${SERVICE_NAME}" default ;;
                disable) rc-update del "${SERVICE_NAME}" default ;;
                is-active) rc-service "${SERVICE_NAME}" status >/dev/null 2>&1 ;;
            esac
            ;;
        procd)
            _sc_init="${ROOT_PREFIX}/etc/init.d/${SERVICE_NAME}"
            _procd_is_running() {
                if command -v ubus >/dev/null 2>&1; then
                    if ubus call service list "{\"name\":\"${SERVICE_NAME}\"}" 2>/dev/null | grep -q '"running":[ \t]*true'; then
                        return 0
                    fi
                fi
                if "${_sc_init}" running >/dev/null 2>&1; then
                    return 0
                fi
                if ps -eo pid=,args= >/dev/null 2>&1; then
                    ps -eo pid=,args= 2>/dev/null | awk -v bin="${INSTALL_DIR}/${PROGRAM_NAME}" '$2 == bin {found=1; exit} END {exit !found}'
                    return $?
                fi
                ps w 2>/dev/null | awk -v bin="${INSTALL_DIR}/${PROGRAM_NAME}" '$1 ~ /^[0-9]+$/ && $5 == bin {found=1; exit} END {exit !found}'
            }
            case "${_sc_act}" in
                start|stop|restart|enable|disable) "${_sc_init}" "${_sc_act}" ;;
                status)
                    if _procd_is_running; then
                        printf '%s (OpenWrt procd) 正在运行。\n' "${SERVICE_NAME}"
                        return 0
                    fi
                    printf '%s (OpenWrt procd) 已停止。\n' "${SERVICE_NAME}"
                    return 3
                    ;;
                is-active)
                    _procd_is_running
                    ;;
            esac
            ;;
        launchd)
            _sc_plist="${ROOT_PREFIX}/Library/LaunchDaemons/com.sixfrp.${SERVICE_NAME}.plist"
            case "${_sc_act}" in
                start)
                    launchctl bootstrap system "${_sc_plist}" 2>/dev/null || launchctl load -w "${_sc_plist}" 2>/dev/null || true
                    launchctl kickstart -k "system/com.sixfrp.${SERVICE_NAME}" 2>/dev/null || true
                    ;;
                stop)
                    launchctl bootout system "${_sc_plist}" 2>/dev/null || launchctl unload "${_sc_plist}" 2>/dev/null || true
                    ;;
                restart)
                    svc_control stop || true
                    sleep 1
                    svc_control start
                    ;;
                status)
                    if ! launchctl print "system/com.sixfrp.${SERVICE_NAME}" 2>/dev/null; then
                        if ! is_root; then
                            prompt_root_escalation "查看 macOS LaunchDaemon 系统服务状态" "status" "1" || return 1
                        fi
                        launchctl list "com.sixfrp.${SERVICE_NAME}"
                    fi
                    ;;
                enable)
                    launchctl enable "system/com.sixfrp.${SERVICE_NAME}" 2>/dev/null || launchctl load -w "${_sc_plist}"
                    ;;
                disable)
                    launchctl disable "system/com.sixfrp.${SERVICE_NAME}" 2>/dev/null || launchctl unload -w "${_sc_plist}"
                    ;;
                is-active)
                    if launchctl print "system/com.sixfrp.${SERVICE_NAME}" 2>/dev/null | grep -q 'state = running'; then
                        return 0
                    fi
                    launchctl list "com.sixfrp.${SERVICE_NAME}" 2>/dev/null | grep -q '"PID"'
                    ;;
            esac
            ;;
        freebsd-rcd)
            _sc_rcd="${ROOT_PREFIX}/usr/local/etc/rc.d/${SERVICE_NAME}"
            case "${_sc_act}" in
                start|stop|restart|status) "${_sc_rcd}" "${_sc_act}" ;;
                enable)
                    if command -v sysrc >/dev/null 2>&1; then
                        sysrc "${SERVICE_NAME}_enable=YES"
                    fi
                    ;;
                disable)
                    if command -v sysrc >/dev/null 2>&1; then
                        sysrc "${SERVICE_NAME}_enable=NO"
                    fi
                    ;;
                is-active) "${_sc_rcd}" status >/dev/null 2>&1 ;;
            esac
            ;;
        openbsd-rcd)
            case "${_sc_act}" in
                start|stop|restart|enable|disable) rcctl "${_sc_act}" "${SERVICE_NAME}" ;;
                status) rcctl check "${SERVICE_NAME}" ;;
                is-active) rcctl check "${SERVICE_NAME}" >/dev/null 2>&1 ;;
            esac
            ;;
        none)
            log_warn "当前安装未启用系统服务管理器 (SERVICE_MANAGER=none)。"
            return 0
            ;;
    esac
}

remove_system_service() {
    svc_control stop >/dev/null 2>&1 || true
    svc_control disable >/dev/null 2>&1 || true

    case "${SVC_MGR}" in
        systemd)
            rm -f "${ROOT_PREFIX}/etc/systemd/system/${SERVICE_NAME}.service"
            if [ -z "${ROOT_PREFIX}" ] && command -v systemctl >/dev/null 2>&1; then
                systemctl daemon-reload >/dev/null 2>&1 || true
                systemctl reset-failed >/dev/null 2>&1 || true
            fi
            ;;
        initd|openrc|procd)
            rm -f "${ROOT_PREFIX}/etc/init.d/${SERVICE_NAME}" "${ROOT_PREFIX}/var/run/${SERVICE_NAME}.pid" "/run/${SERVICE_NAME}.pid" 2>/dev/null || true
            ;;
        launchd)
            rm -f "${ROOT_PREFIX}/Library/LaunchDaemons/com.sixfrp.${SERVICE_NAME}.plist"
            ;;
        freebsd-rcd)
            rm -f "${ROOT_PREFIX}/usr/local/etc/rc.d/${SERVICE_NAME}" "${ROOT_PREFIX}/etc/rc.conf.d/${SERVICE_NAME}"
            ;;
        openbsd-rcd)
            rm -f "${ROOT_PREFIX}/etc/rc.d/${SERVICE_NAME}"
            ;;
    esac
}

# ------------------------------------------------------------------------------
# Actions: Install, Update/Upgrade, Info, Config, Logs, Status, Version, Uninstall
# ------------------------------------------------------------------------------
gather_install_config() {
    _gic_env="${INSTALL_DIR}/.env"
    _gic_meta="${INSTALL_DIR}/.metadata"

    _def_id="${ARG_CLIENT_ID:-$(read_kv_file "${_gic_env}" "FRPPC_ID")}"
    _def_secret="${ARG_CLIENT_SECRET:-$(read_kv_file "${_gic_env}" "FRPPC_SECRET")}"
    _def_rpc="${ARG_RPC_URL:-$(read_kv_file "${_gic_env}" "FRPPC_RPC_URL")}"
    _def_wait="${ARG_WAIT_MOUNTS:-$(read_kv_file "${_gic_meta}" "WAIT_MOUNTS")}"
    _def_rs="${ARG_ENABLE_REMOTE_SHELL:-$(read_kv_file "${_gic_env}" "FRPPC_FEATURES_ENABLE_REMOTE_SHELL")}"
    _def_totp="${ARG_TOTP_SECRET:-$(read_kv_file "${_gic_env}" "FRPPC_FEATURES_TOTP_SECRET")}"
    _def_log="${ARG_LOG_LEVEL:-$(read_kv_file "${_gic_env}" "LOG_LEVEL")}"
    _def_sync="${ARG_SYNC_INTERVAL:-$(read_kv_file "${_gic_env}" "FRPPC_SYNC_INTERVAL_SECONDS")}"

    [ -z "${_def_rs}" ] && _def_rs="true"
    [ -z "${_def_log}" ] && _def_log="info"
    [ -z "${_def_sync}" ] && _def_sync="30"

    if is_interactive; then
        printf '\n%s------------------------------------------------------------------%s\n' "${C_CYAN}" "${C_RESET}"
        printf '  %s请输入 sixfrp 客户端 (frppc) 配置参数%s\n' "${C_BOLD}" "${C_RESET}"
        printf '%s------------------------------------------------------------------%s\n' "${C_CYAN}" "${C_RESET}"

        if [ -z "${ARG_CLIENT_ID}" ]; then
            while :; do
                prompt_line "1. 客户端 ID (FRPPC_ID，必填)" "${_def_id}"
                _def_id="${PROMPT_RESULT}"
                if [ -n "${_def_id}" ]; then
                    break
                fi
                log_warn "客户端 ID 不能为空，请从 sixfrp 控制台获取。"
            done
        fi

        if [ -z "${ARG_CLIENT_SECRET}" ]; then
            while :; do
                prompt_secret "2. 客户端密钥 (FRPPC_SECRET，必填)" "${_def_secret}"
                _def_secret="${PROMPT_RESULT}"
                if [ -n "${_def_secret}" ]; then
                    break
                fi
                log_warn "客户端密钥不能为空，请从 sixfrp 控制台获取。"
            done
        fi

        if [ -z "${ARG_RPC_URL}" ]; then
            while :; do
                prompt_line "3. Master 接入地址 (例如 wss://<master域名>/grpc-ws)" "${_def_rpc}"
                _def_rpc="${PROMPT_RESULT}"
                if [ -n "${_def_rpc}" ]; then
                    break
                fi
                log_warn "接入地址 (FRPPC_RPC_URL) 不能为空。"
            done
        fi

        if [ -z "${EXPLICIT_INSTALL_DIR}" ]; then
            while :; do
                prompt_line "4. 安装目录 (必须为绝对路径，服务启动前会等待该目录所在磁盘挂载)" "${INSTALL_DIR}"
                case "${PROMPT_RESULT}" in
                    *' '*|*'	'*|*'"'*|*"'"*|*';'*|*'&'*|*'|'*|*'`'*|*'$'*)
                        log_warn "安装目录不能包含空格或特殊字符。"
                        ;;
                    /*)
                        INSTALL_DIR="${PROMPT_RESULT}"
                        break
                        ;;
                    *)
                        log_warn "安装目录必须以 / 开头 (例如 /usr/local/frppc)。"
                        ;;
                esac
            done
        fi

        if [ -z "${EXPLICIT_WAIT_MOUNTS}" ]; then
            prompt_line "5. 额外需等待挂载的目标磁盘路径 (多个空格分隔，可留空)" "${_def_wait}"
            _def_wait="${PROMPT_RESULT}"
        fi

        if [ -z "${ARG_ENABLE_REMOTE_SHELL}" ]; then
            if [ "${_def_rs}" = "false" ]; then
                if prompt_yes_no "6. 是否允许控制台远程终端 (PTY)?" "n"; then
                    _def_rs="true"
                else
                    _def_rs="false"
                fi
            else
                if prompt_yes_no "6. 是否允许控制台远程终端 (PTY)?" "y"; then
                    _def_rs="true"
                else
                    _def_rs="false"
                fi
            fi
        fi

        if [ -z "${ARG_LOG_LEVEL}" ]; then
            prompt_line "7. 日志级别 (debug / info / warning / error)" "${_def_log}"
            case "${PROMPT_RESULT}" in
                debug|info|warning|error) _def_log="${PROMPT_RESULT}" ;;
                warn) _def_log="warning" ;;
                *) log_warn "未知日志级别 ${PROMPT_RESULT}，使用默认 info"; _def_log="info" ;;
            esac
        fi
    fi

    if [ -z "${_def_id}" ]; then
        die "缺少客户端 ID，请通过 -i <客户端ID> 或环境变量 FRPPC_ID 指定。"
    fi
    if [ -z "${_def_secret}" ]; then
        die "缺少客户端密钥，请通过 -s <密钥> 或环境变量 FRPPC_SECRET 指定。"
    fi
    if [ -z "${_def_rpc}" ]; then
        die "缺少 Master 接入地址，请通过 --rpc-url <地址> 或环境变量 FRPPC_RPC_URL 指定。"
    fi

    case "${INSTALL_DIR}" in
        *' '*|*'	'*|*'"'*|*"'"*|*';'*|*'&'*|*'|'*|*'`'*|*'$'*)
            die "安装目录不能包含空格或特殊字符: ${INSTALL_DIR}"
            ;;
        /*) ;;
        *) die "安装目录必须为绝对路径 (以 / 开头): ${INSTALL_DIR}" ;;
    esac
    case "${BIN_DIR}" in
        *' '*|*'	'*|*'"'*|*"'"*|*';'*|*'&'*|*'|'*|*'`'*|*'$'*)
            die "命令行目录不能包含空格或特殊字符: ${BIN_DIR}"
            ;;
        /*) ;;
        *) die "命令行目录必须为绝对路径 (以 / 开头): ${BIN_DIR}" ;;
    esac

    _def_wait=$(validate_mount_paths "${_def_wait}")

    CFG_ID="${_def_id}"
    CFG_SECRET="${_def_secret}"
    CFG_RPC_URL="${_def_rpc}"
    CFG_WAIT_MOUNTS="${_def_wait}"
    CFG_REMOTE_SHELL="${_def_rs}"
    CFG_TOTP="${_def_totp}"
    CFG_LOG_LEVEL="${_def_log}"
    CFG_SYNC_INTERVAL="${_def_sync}"
}

action_install() {
    detect_platform_all
    load_local_install_info

    # If installing a system service OR writing to system directories as non-root,
    # prompt the user to escalate to root!
    if ! is_root; then
        _ai_need_root=0
        _ai_reason=""
        if [ "${SVC_MGR}" != "none" ]; then
            _ai_need_root=1
            _ai_reason="安装系统服务 (${SVC_MGR}) 及写入系统目录 (${INSTALL_DIR})"
        elif ! path_writable_or_creatable "${INSTALL_DIR}" || ! path_writable_or_creatable "${BIN_DIR}"; then
            _ai_need_root=1
            _ai_reason="写入安装目录 (${INSTALL_DIR} / ${BIN_DIR})"
        fi

        if [ "${_ai_need_root}" -eq 1 ]; then
            if ! prompt_root_escalation "${_ai_reason}" "install" "1"; then
                if is_interactive; then
                    _ai_user_dir="${HOME:-/tmp}/.local/${PROGRAM_NAME}"
                    _ai_user_bin="${HOME:-/tmp}/.local/bin"
                    if prompt_yes_no "未授予 root 权限，无法安装系统服务 (${SVC_MGR})。是否仅在当前用户目录 (${_ai_user_dir}) 免 root 安装二进制与命令行工具（不注册系统服务）?" "n"; then
                        SVC_MGR="none"
                        ARG_SERVICE_MANAGER="none"
                        INSTALL_DIR="${_ai_user_dir}"
                        BIN_DIR="${_ai_user_bin}"
                    else
                        log_info "已取消安装。"
                        return 0
                    fi
                else
                    die "${_ai_reason} 需要 root 权限。"
                fi
            fi
        fi
    fi

    print_banner
    ensure_dependencies

    log_info "系统平台检测结果: ${OS_DISTRO} ${OS_VERSION} (${OS_NAME}/${ARCH_NAME} -> ${PLATFORM_KEY})"
    log_info "服务管理器检测结果: ${SVC_MGR}"

    if [ -n "${DIRECT_ARCHIVE_URL}" ]; then
        REMOTE_URL="${DIRECT_ARCHIVE_URL}"
        REMOTE_VERSION="${TARGET_VERSION}"
        REMOTE_SHA256=""
    else
        log_info "正在查询最新 ${PROGRAM_NAME} 发布版本 ..."
        if ! fetch_remote_release_info; then
            die "无法获取平台 ${PLATFORM_KEY} 的版本发布信息，请检查网络连接。"
        fi
        log_ok "远端最新版本: v${REMOTE_VERSION} (${PLATFORM_KEY})"
    fi

    # Check if already installed and prompt upgrade or re-install
    if is_installed && [ "${FORCE_ACTION}" != "1" ]; then
        if [ -n "${LOCAL_VERSION}" ] && [ -n "${REMOTE_VERSION}" ] && version_gt "${REMOTE_VERSION}" "${LOCAL_VERSION}"; then
            log_warn "检测到已安装 ${PROGRAM_NAME} v${LOCAL_VERSION}，发现新版本 v${REMOTE_VERSION}！"
            if is_interactive && [ -z "${ARG_CLIENT_ID}" ] && [ -z "${ARG_CLIENT_SECRET}" ]; then
                if prompt_yes_no "是否直接保留现有配置并升级到 v${REMOTE_VERSION}?" "y"; then
                    action_update
                    return $?
                fi
            fi
        else
            log_warn "检测到 ${PROGRAM_NAME} 已安装 (当前版本: v${LOCAL_VERSION:-unknown})。"
            if is_interactive; then
                if ! prompt_yes_no "是否继续重新安装 / 更新配置?" "y"; then
                    log_info "已取消安装。"
                    return 0
                fi
            fi
        fi
    fi

    gather_install_config

    printf '\n============== 请确认安装配置 ==============\n'
    printf '目标平台         : %s%s (%s)%s\n' "${C_GREEN}" "${PLATFORM_KEY}" "${OS_DISTRO} ${OS_VERSION}" "${C_RESET}"
    printf '安装版本         : %sv%s%s\n' "${C_GREEN}" "${REMOTE_VERSION}" "${C_RESET}"
    printf '安装目录         : %s%s%s\n' "${C_GREEN}" "${INSTALL_DIR}" "${C_RESET}"
    printf '二进制路径       : %s%s/%s%s\n' "${C_GREEN}" "${INSTALL_DIR}" "${PROGRAM_NAME}" "${C_RESET}"
    printf '命令行管理工具   : %s%s/%s%s\n' "${C_GREEN}" "${BIN_DIR}" "${CLI_NAME}" "${C_RESET}"
    printf '系统服务类型     : %s%s%s\n' "${C_GREEN}" "${SVC_MGR}" "${C_RESET}"
    printf '等待挂载磁盘路径 : %s%s%s\n' "${C_GREEN}" "${INSTALL_DIR}${CFG_WAIT_MOUNTS:+ ${CFG_WAIT_MOUNTS}}" "${C_RESET}"
    printf '客户端 ID        : %s%s%s\n' "${C_GREEN}" "${CFG_ID}" "${C_RESET}"
    printf '客户端密钥       : %s%s%s\n' "${C_GREEN}" "$(mask_secret "${CFG_SECRET}")" "${C_RESET}"
    printf 'Master 接入地址  : %s%s%s\n' "${C_GREEN}" "${CFG_RPC_URL}" "${C_RESET}"
    printf '远程终端 (PTY)   : %s%s%s\n' "${C_GREEN}" "${CFG_REMOTE_SHELL}" "${C_RESET}"
    printf '日志级别         : %s%s%s\n' "${C_GREEN}" "${CFG_LOG_LEVEL}" "${C_RESET}"
    printf '============================================\n\n'

    if ! prompt_yes_no "确认开始安装 ${PROGRAM_NAME}?" "y"; then
        log_info "已取消安装。"
        return 0
    fi

    download_and_install_binary "${REMOTE_URL}" "${REMOTE_SHA256}" "${REMOTE_VERSION}"
    install_cli_tool
    write_env_config "${CFG_ID}" "${CFG_SECRET}" "${CFG_RPC_URL}" "${CFG_REMOTE_SHELL}" "${CFG_TOTP}" "${CFG_LOG_LEVEL}" "${CFG_SYNC_INTERVAL}"
    install_system_service "${CFG_WAIT_MOUNTS}"
    write_metadata "${CFG_WAIT_MOUNTS}"

    if [ -z "${ROOT_PREFIX}" ] && [ "${SVC_MGR}" != "none" ]; then
        log_info "正在启动 ${SERVICE_NAME} 服务 ..."
        if svc_control restart; then
            log_ok "${SERVICE_NAME} 服务启动成功！"
        else
            log_err "${SERVICE_NAME} 服务启动失败，请使用 '${CLI_NAME} logs' 或 '${CLI_NAME} status' 查看原因。"
            return 1
        fi
    fi

    printf '\n%s┌──────────────────────────────────────────────────────┐%s\n' "${C_GREEN}" "${C_RESET}"
    printf '%s│   sixfrp 客户端 (frppc) 安装完成！                   │%s\n' "${C_GREEN}" "${C_RESET}"
    printf '%s└──────────────────────────────────────────────────────┘%s\n\n' "${C_GREEN}" "${C_RESET}"
    printf '常用管理命令 (命令行工具 %s，不与二进制 %s 重名):\n' "${CLI_NAME}" "${PROGRAM_NAME}"
    printf '  查看状态 : %s%s status%s\n' "${C_PINK}" "${CLI_NAME}" "${C_RESET}"
    printf '  配置信息 : %s%s info%s\n' "${C_PINK}" "${CLI_NAME}" "${C_RESET}"
    printf '  实时日志 : %s%s logs -f%s\n' "${C_PINK}" "${CLI_NAME}" "${C_RESET}"
    printf '  修改配置 : %s%s config%s\n' "${C_PINK}" "${CLI_NAME}" "${C_RESET}"
    printf '  重启服务 : %s%s restart%s\n' "${C_PINK}" "${CLI_NAME}" "${C_RESET}"
    printf '  检查升级 : %s%s update%s\n\n' "${C_PINK}" "${CLI_NAME}" "${C_RESET}"
    return 0
}

ensure_write_or_service_root() {
    _ewsr_desc="$1"
    _ewsr_act="$2"
    _ewsr_yes="${3:-0}"
    if is_root; then
        return 0
    fi
    if [ "${SVC_MGR}" != "none" ] || ! path_writable_or_creatable "${INSTALL_DIR}" || ! path_writable_or_creatable "${BIN_DIR}"; then
        prompt_root_escalation "${_ewsr_desc}" "${_ewsr_act}" "0" "${_ewsr_yes}"
    elif [ -e "${INSTALL_DIR}/.env" ] && [ ! -w "${INSTALL_DIR}/.env" ]; then
        prompt_root_escalation "${_ewsr_desc}" "${_ewsr_act}" "0" "${_ewsr_yes}"
    fi
}

action_update() {
    detect_platform_all
    ensure_dependencies
    load_local_install_info

    if ! is_installed; then
        log_warn "当前系统尚未安装 ${PROGRAM_NAME}。"
        if is_interactive && prompt_yes_no "是否现在安装 ${PROGRAM_NAME}?" "y"; then
            action_install
            return $?
        fi
        die "${PROGRAM_NAME} 未安装，无法执行升级。"
    fi

    _au_wait=$(read_kv_file "${INSTALL_DIR}/.metadata" "WAIT_MOUNTS")
    if [ -n "${ARG_WAIT_MOUNTS}" ]; then
        _au_wait=$(validate_mount_paths "${ARG_WAIT_MOUNTS}")
    fi

    # Mode 1: Direct URL upgrade (used by FRPPC_UPGRADE_COMMAND="{{url}}" or manual --url)
    if [ -n "${DIRECT_ARCHIVE_URL}" ]; then
        ensure_write_or_service_root "升级 ${PROGRAM_NAME} 并管理服务 (${SVC_MGR})" "update"
        log_info "使用指定归档地址升级 ${PROGRAM_NAME}: ${DIRECT_ARCHIVE_URL}"
        _au_ver="${TARGET_VERSION}"
        if [ "${_au_ver}" = "latest" ]; then
            _au_tag=$(printf '%s' "${DIRECT_ARCHIVE_URL}" | awk '
                /\/releases\/download\/[^\/]+\// {
                    u = $0
                    sub(/^.*\/releases\/download\//, "", u)
                    sub(/\/.*$/, "", u)
                    print u
                }')
            if [ -n "${_au_tag}" ]; then
                _au_ver=$(normalize_ver "${_au_tag}")
            else
                _au_ver="${LOCAL_VERSION:-custom}"
            fi
        fi

        # Atomically replace binary BEFORE restarting service so cgroup teardown cannot abort download
        download_and_install_binary "${DIRECT_ARCHIVE_URL}" "" "${_au_ver}"
        write_metadata "${_au_wait}"
        if [ -z "${ROOT_PREFIX}" ] && [ "${SVC_MGR}" != "none" ]; then
            log_info "正在重启 ${SERVICE_NAME} 服务以应用新版本 ..."
            svc_control restart
        fi
        log_ok "${PROGRAM_NAME} 已升级完成 (版本: v${LOCAL_VERSION})！"
        return 0
    fi

    # Mode 2: Check remote release summary.yml first (works as non-root!)
    log_info "正在检查 ${PROGRAM_NAME} (${PLATFORM_KEY}) 最新版本 ..."
    if ! fetch_remote_release_info; then
        die "无法获取远端版本信息，请检查网络连接。"
    fi

    printf '  当前本地版本 : %sv%s%s\n' "${C_BLUE}" "${LOCAL_VERSION:-unknown}" "${C_RESET}"
    printf '  远端最新版本 : %sv%s%s\n' "${C_GREEN}" "${REMOTE_VERSION}" "${C_RESET}"

    _au_need=0
    if [ "${FORCE_ACTION}" = "1" ]; then
        _au_need=1
    elif [ -z "${LOCAL_VERSION}" ]; then
        _au_need=1
    elif [ "${CHANNEL}" = "nightly" ] && [ -n "${REMOTE_SHA256}" ] && [ "${REMOTE_SHA256}" != "${LOCAL_SHA256}" ]; then
        _au_need=1
    elif version_gt "${REMOTE_VERSION}" "${LOCAL_VERSION}"; then
        _au_need=1
    elif [ "${TARGET_VERSION}" != "latest" ] && [ "$(normalize_ver "${TARGET_VERSION}")" != "${LOCAL_VERSION}" ]; then
        _au_need=1
    fi

    if [ "${_au_need}" -eq 0 ]; then
        log_ok "当前 ${PROGRAM_NAME} (v${LOCAL_VERSION}) 已是最新版本，无需升级。"
        return 0
    fi

    log_warn "发现可用更新: v${LOCAL_VERSION:-unknown} -> v${REMOTE_VERSION}"
    if ! prompt_yes_no "是否立即下载并升级 ${PROGRAM_NAME} 到 v${REMOTE_VERSION}?" "y"; then
        log_info "已取消升级。"
        return 0
    fi

    # User confirmed upgrade -> prompt root escalation if needed (passing -y only after elevation confirmed)
    if ! is_root; then
        ensure_write_or_service_root "升级 ${PROGRAM_NAME} 至 v${REMOTE_VERSION} 并重启服务 (${SVC_MGR})" "update" "1"
    fi

    # Atomically replace binary first, refresh CLI & service scripts, then restart service
    download_and_install_binary "${REMOTE_URL}" "${REMOTE_SHA256}" "${REMOTE_VERSION}"
    install_cli_tool
    install_system_service "${_au_wait}"
    write_metadata "${_au_wait}"

    if [ -z "${ROOT_PREFIX}" ] && [ "${SVC_MGR}" != "none" ]; then
        log_info "正在重启 ${SERVICE_NAME} 服务 ..."
        if ! svc_control restart; then
            log_err "${SERVICE_NAME} 重启失败，请运行 '${CLI_NAME} logs' 检查日志（旧版本备份位于 ${INSTALL_DIR}/${PROGRAM_NAME}.bak）。"
            return 1
        fi
    fi

    log_ok "${PROGRAM_NAME} 已成功升级至 v${LOCAL_VERSION}！"
    return 0
}

action_check_update() {
    detect_platform_all
    ensure_dependencies
    load_local_install_info

    if ! fetch_remote_release_info; then
        die "无法获取远端版本信息。"
    fi

    if ! is_installed; then
        log_warn "当前尚未安装 ${PROGRAM_NAME}，最新可用版本: v${REMOTE_VERSION} (${PLATFORM_KEY})"
        if is_interactive && prompt_yes_no "是否立即安装 ${PROGRAM_NAME} v${REMOTE_VERSION}?" "y"; then
            action_install
        fi
        return 0
    fi

    printf '本地版本: v%s\n' "${LOCAL_VERSION:-unknown}"
    printf '最新版本: v%s\n' "${REMOTE_VERSION}"
    if [ -z "${LOCAL_VERSION}" ] || version_gt "${REMOTE_VERSION}" "${LOCAL_VERSION}"; then
        log_warn "有新版本可升级！运行 '${CLI_NAME} update' 即可升级。"
        if is_interactive && prompt_yes_no "是否现在执行升级?" "y"; then
            action_update
        fi
    else
        log_ok "${PROGRAM_NAME} 已是最新版本 (v${LOCAL_VERSION})。"
    fi
}

action_info() {
    detect_platform_all
    load_local_install_info

    if ! is_installed && [ ! -e "${INSTALL_DIR}/.env" ]; then
        die "${PROGRAM_NAME} 尚未安装 (目录 ${INSTALL_DIR} 不存在)。"
    fi

    _ai_env="${INSTALL_DIR}/.env"
    _ai_meta="${INSTALL_DIR}/.metadata"
    _ai_env_readable=1
    if [ -e "${_ai_env}" ] && [ ! -r "${_ai_env}" ]; then
        if ! prompt_root_escalation "读取客户端配置文件 (${_ai_env})" "info" "1"; then
            _ai_env_readable=0
        fi
    fi

    if [ "${_ai_env_readable}" -eq 1 ]; then
        _ai_id=$(read_kv_file "${_ai_env}" "FRPPC_ID")
        _ai_secret_disp=$(mask_secret "$(read_kv_file "${_ai_env}" "FRPPC_SECRET")")
        _ai_rpc=$(read_kv_file "${_ai_env}" "FRPPC_RPC_URL")
        _ai_rs=$(read_kv_file "${_ai_env}" "FRPPC_FEATURES_ENABLE_REMOTE_SHELL")
        _ai_totp=$(read_kv_file "${_ai_env}" "FRPPC_FEATURES_TOTP_SECRET")
        _ai_totp_disp=$([ -n "${_ai_totp}" ] && printf '已启用' || printf '未启用')
        _ai_log=$(read_kv_file "${_ai_env}" "LOG_LEVEL")
        _ai_sync=$(read_kv_file "${_ai_env}" "FRPPC_SYNC_INTERVAL_SECONDS")
    else
        _ai_id="(需要 root 权限读取)"
        _ai_secret_disp="(需要 root 权限读取)"
        _ai_rpc="(需要 root 权限读取)"
        _ai_rs="(需要 root 权限读取)"
        _ai_totp_disp="(需要 root 权限读取)"
        _ai_log="(需要 root 权限读取)"
        _ai_sync="(需要 root 权限读取)"
    fi
    _ai_wait=$(read_kv_file "${_ai_meta}" "WAIT_MOUNTS")

    _ai_state="未运行 / 未知"
    if [ -z "${ROOT_PREFIX}" ] && [ "${SVC_MGR}" != "none" ]; then
        if svc_control is-active >/dev/null 2>&1; then
            _ai_state="${C_GREEN}运行中 (active)${C_RESET}"
        else
            _ai_state="${C_RED}已停止 (inactive)${C_RESET}"
        fi
    fi

    print_banner
    printf '================ %s 配置与运行信息 ================\n' "${PROGRAM_NAME}"
    printf '运行状态         : %s\n' "${_ai_state}"
    printf '当前版本         : %sv%s%s\n' "${C_GREEN}" "${LOCAL_VERSION:-unknown}" "${C_RESET}"
    printf '运行平台         : %s (%s %s)\n' "${PLATFORM_KEY}" "${OS_DISTRO}" "${OS_VERSION}"
    printf '服务管理方式     : %s\n' "${SVC_MGR}"
    printf '安装目录         : %s\n' "${INSTALL_DIR}"
    printf '二进制路径       : %s/%s\n' "${INSTALL_DIR}" "${PROGRAM_NAME}"
    printf '管理工具命令     : %s/%s\n' "${BIN_DIR}" "${CLI_NAME}"
    printf '配置文件         : %s\n' "${_ai_env}"
    printf '日志目录         : %s/storage/logs\n' "${INSTALL_DIR}"
    printf '等待挂载磁盘路径 : %s\n' "${INSTALL_DIR}${_ai_wait:+ ${_ai_wait}}"
    printf '%s\n' "------------------------------------------------------"
    printf '客户端 ID        : %s%s%s\n' "${C_GREEN}" "${_ai_id:-(未配置)}" "${C_RESET}"
    printf '客户端密钥       : %s%s%s\n' "${C_YELLOW}" "${_ai_secret_disp}" "${C_RESET}"
    printf 'Master 接入地址  : %s%s%s\n' "${C_GREEN}" "${_ai_rpc:-(未配置)}" "${C_RESET}"
    printf '同步周期 (秒)    : %s\n' "${_ai_sync:-30}"
    printf '远程终端 (PTY)   : %s\n' "${_ai_rs:-true}"
    printf 'TOTP 门禁        : %s\n' "${_ai_totp_disp}"
    printf '日志级别         : %s\n' "${_ai_log:-info}"
    printf '======================================================\n\n'
    printf '管理命令: %s%s {start|stop|restart|status|enable|disable|logs|info|config|update|uninstall|version}%s\n' "${C_CYAN}" "${CLI_NAME}" "${C_RESET}"
}

action_config() {
    detect_platform_all
    load_local_install_info
    ensure_write_or_service_root "修改 ${PROGRAM_NAME} 配置及服务设置" "config"

    _ac_env="${INSTALL_DIR}/.env"
    if [ ! -f "${_ac_env}" ]; then
        die "未找到配置文件 ${_ac_env}，请先执行安装。"
    fi

    # Allow direct flag updates (e.g. frppc-cmd config --log-level debug) without forcing full wizard
    if [ -n "${ARG_CLIENT_ID}" ] || [ -n "${ARG_CLIENT_SECRET}" ] || [ -n "${ARG_RPC_URL}" ] || [ -n "${EXPLICIT_WAIT_MOUNTS}" ] || [ -n "${ARG_ENABLE_REMOTE_SHELL}" ] || [ -n "${ARG_TOTP_SECRET}" ] || [ -n "${ARG_LOG_LEVEL}" ] || [ -n "${ARG_SYNC_INTERVAL}" ]; then
        _ac_ni_save="${FRPPC_NONINTERACTIVE:-0}"
        FRPPC_NONINTERACTIVE=1
        gather_install_config
        FRPPC_NONINTERACTIVE="${_ac_ni_save}"
        write_env_config "${CFG_ID}" "${CFG_SECRET}" "${CFG_RPC_URL}" "${CFG_REMOTE_SHELL}" "${CFG_TOTP}" "${CFG_LOG_LEVEL}" "${CFG_SYNC_INTERVAL}"
        if [ -n "${EXPLICIT_WAIT_MOUNTS}" ]; then
            install_system_service "${CFG_WAIT_MOUNTS}"
            write_metadata "${CFG_WAIT_MOUNTS}"
        fi
    elif is_interactive; then
        printf '请选择配置修改方式:\n'
        printf '  1) 交互式向导修改配置 (推荐)\n'
        printf '  2) 使用文本编辑器直接编辑 %s\n' "${_ac_env}"
        printf '  0) 取消\n'
        prompt_line "请输入选项 [0-2]" "1"
        case "${PROMPT_RESULT}" in
            1)
                gather_install_config
                write_env_config "${CFG_ID}" "${CFG_SECRET}" "${CFG_RPC_URL}" "${CFG_REMOTE_SHELL}" "${CFG_TOTP}" "${CFG_LOG_LEVEL}" "${CFG_SYNC_INTERVAL}"
                install_system_service "${CFG_WAIT_MOUNTS}"
                write_metadata "${CFG_WAIT_MOUNTS}"
                ;;
            2)
                _ac_editor="${VISUAL:-${EDITOR:-vi}}"
                if ! command -v "${_ac_editor}" >/dev/null 2>&1; then
                    for _e in nano vi; do
                        if command -v "${_e}" >/dev/null 2>&1; then
                            _ac_editor="${_e}"
                            break
                        fi
                    done
                fi
                "${_ac_editor}" "${_ac_env}"
                ;;
            *)
                log_info "已取消配置修改。"
                return 0
                ;;
        esac
    else
        die "非交互模式下修改配置请传入参数 (例如: -i / -s / --rpc-url / --wait-mount)。"
    fi

    if [ -z "${ROOT_PREFIX}" ] && [ "${SVC_MGR}" != "none" ]; then
        if prompt_yes_no "配置已保存，是否立即重启 ${SERVICE_NAME} 服务使其生效?" "y"; then
            svc_control restart
            log_ok "${SERVICE_NAME} 服务已重启。"
        fi
    fi
}

action_logs() {
    detect_platform_all
    load_local_install_info
    _al_log_dir="${INSTALL_DIR}/storage/logs"

    if [ -d "${_al_log_dir}" ] && [ ! -r "${_al_log_dir}" ] && ! is_root; then
        prompt_root_escalation "读取系统日志目录 (${_al_log_dir})" "logs" "0"
    fi

    # Prefer latest daily application log file if present, otherwise systemd journal / OpenWrt logread
    _al_latest=""
    if [ -d "${_al_log_dir}" ]; then
        _al_latest=$(ls -1t "${_al_log_dir}"/*.log 2>/dev/null | head -n 1 || true)
    fi

    if [ -n "${_al_latest}" ] && [ ! -r "${_al_latest}" ] && ! is_root; then
        prompt_root_escalation "读取服务日志文件 (${_al_latest})" "logs" "0"
    fi

    if [ -n "${_al_latest}" ] && [ -s "${_al_latest}" ]; then
        log_info "查看日志文件: ${_al_latest}"
        if [ "${LOG_FOLLOW}" -eq 1 ]; then
            tail -n "${LOG_LINES}" -f "${_al_latest}"
        else
            tail -n "${LOG_LINES}" "${_al_latest}"
        fi
        return $?
    fi

    if [ "${SVC_MGR}" = "systemd" ] && command -v journalctl >/dev/null 2>&1; then
        if ! is_root && ! journalctl -u "${SERVICE_NAME}.service" -n 1 >/dev/null 2>&1; then
            prompt_root_escalation "通过 journalctl 读取系统服务日志" "logs" "0"
        fi
        if [ "${LOG_FOLLOW}" -eq 1 ]; then
            journalctl -u "${SERVICE_NAME}.service" -n "${LOG_LINES}" -f
        else
            journalctl -u "${SERVICE_NAME}.service" -n "${LOG_LINES}" --no-pager
        fi
        return $?
    fi

    if [ "${SVC_MGR}" = "procd" ] && command -v logread >/dev/null 2>&1; then
        if [ "${LOG_FOLLOW}" -eq 1 ]; then
            logread -e "${SERVICE_NAME}" -f
        else
            logread -e "${SERVICE_NAME}" | tail -n "${LOG_LINES}"
        fi
        return $?
    fi

    log_warn "暂未找到日志文件 (${_al_log_dir})。"
}

action_status() {
    detect_platform_all
    load_local_install_info

    if ! is_installed; then
        log_warn "${PROGRAM_NAME} 尚未安装。运行 'sh $0 install' 即可安装。"
        return 1
    fi

    log_info "${PROGRAM_NAME} 本地版本: v${LOCAL_VERSION:-unknown} | 平台: ${PLATFORM_KEY} | 服务管理: ${SVC_MGR}"
    if [ -z "${ROOT_PREFIX}" ] && [ "${SVC_MGR}" != "none" ]; then
        svc_control status
        return $?
    fi
    return 0
}

action_version() {
    detect_platform_all
    load_local_install_info
    printf '%s version: %s\n' "${PROGRAM_NAME}" "${LOCAL_VERSION:-not-installed}"
    printf '%s version: %s (%s)\n' "${CLI_NAME}" "${SCRIPT_VERSION}" "${PLATFORM_KEY}"
}

action_uninstall() {
    detect_platform_all
    load_local_install_info

    if ! is_installed && [ ! -d "${INSTALL_DIR}" ] && [ ! -e "${BIN_DIR}/${CLI_NAME}" ]; then
        log_warn "${PROGRAM_NAME} 尚未安装，无需卸载。"
        return 0
    fi

    ensure_write_or_service_root "卸载 ${PROGRAM_NAME} 并移除系统服务 (${SVC_MGR})" "uninstall"
    print_banner

    if ! prompt_yes_no "确定要卸载 ${PROGRAM_NAME} 并移除系统服务吗?" "n"; then
        log_info "已取消卸载。"
        return 0
    fi

    _au_purge="${PURGE_DATA}"
    if [ "${_au_purge}" != "1" ] && is_interactive && [ -f "${INSTALL_DIR}/.env" ]; then
        if prompt_yes_no "是否同时删除配置文件 (${INSTALL_DIR}/.env) 和日志?" "n"; then
            _au_purge=1
        fi
    fi

    log_info "正在停止并移除 ${SERVICE_NAME} 服务 ..."
    remove_system_service

    rm -f "${BIN_DIR}/${CLI_NAME}"
    if [ -L "${BIN_DIR}/${PROGRAM_NAME}" ]; then
        rm -f "${BIN_DIR}/${PROGRAM_NAME}"
    fi
    if [ -L "${ROOT_PREFIX}/usr/bin/${CLI_NAME}" ]; then
        rm -f "${ROOT_PREFIX}/usr/bin/${CLI_NAME}"
    fi
    if [ -L "${ROOT_PREFIX}/usr/bin/${PROGRAM_NAME}" ]; then
        rm -f "${ROOT_PREFIX}/usr/bin/${PROGRAM_NAME}"
    fi

    if [ "${_au_purge}" = "1" ]; then
        rm -rf "${INSTALL_DIR}"
        log_ok "已彻底卸载 ${PROGRAM_NAME}（包括配置文件与日志）。"
    else
        rm -f "${INSTALL_DIR}/${PROGRAM_NAME}" \
              "${INSTALL_DIR}/${PROGRAM_NAME}.bak" \
              "${INSTALL_DIR}/${CTL_FILENAME}" \
              "${INSTALL_DIR}/wait-ready.sh" \
              "${INSTALL_DIR}/launchd-run.sh" \
              "${INSTALL_DIR}/.metadata"
        log_ok "已卸载 ${PROGRAM_NAME} 服务与程序（已保留配置文件 ${INSTALL_DIR}/.env）。"
    fi
    return 0
}

# ------------------------------------------------------------------------------
# Interactive Smart Entry Menu (non-root friendly; prompts root when needed)
# ------------------------------------------------------------------------------
interactive_entry() {
    print_banner "clear"
    detect_platform_all
    ensure_dependencies
    check_shell_update
    load_local_install_info

    printf '系统检测 : %s%s %s%s (%s)\n' "${C_GREEN}" "${OS_DISTRO}" "${OS_VERSION}" "${C_RESET}" "${PLATFORM_KEY}"
    printf '服务类型 : %s%s%s\n' "${C_GREEN}" "${SVC_MGR}" "${C_RESET}"
    if is_root; then
        printf '当前权限 : %sroot%s\n' "${C_GREEN}" "${C_RESET}"
    else
        printf '当前权限 : %s普通用户 (涉及系统服务/系统目录操作时将提示提权至 root)%s\n' "${C_YELLOW}" "${C_RESET}"
    fi

    _ie_has_remote=0
    if fetch_remote_release_info; then
        _ie_has_remote=1
    fi

    # Case 1: Not yet installed -> prompt to install immediately
    if ! is_installed; then
        if [ "${_ie_has_remote}" -eq 1 ]; then
            printf '当前状态 : %s尚未安装%s (最新可用版本: %sv%s%s)\n\n' "${C_YELLOW}" "${C_RESET}" "${C_GREEN}" "${REMOTE_VERSION}" "${C_RESET}"
        else
            printf '当前状态 : %s尚未安装%s\n\n' "${C_YELLOW}" "${C_RESET}"
        fi

        if ! is_interactive; then
            show_help
            exit 1
        fi

        if prompt_yes_no "检测到尚未安装 ${PROGRAM_NAME}，是否立即开始安装?" "y"; then
            action_install
            return $?
        fi
        log_info "已退出。稍后可运行 'sh $0 install' 进行安装。"
        return 0
    fi

    # Case 2: Installed -> check if upgrade is available and prompt user!
    _ie_has_update=0
    if [ "${_ie_has_remote}" -eq 1 ]; then
        if [ -z "${LOCAL_VERSION}" ] || version_gt "${REMOTE_VERSION}" "${LOCAL_VERSION}"; then
            _ie_has_update=1
        fi
    fi

    if [ "${_ie_has_update}" -eq 1 ]; then
        printf '当前状态 : 已安装 %sv%s%s -> %s发现新版本 v%s 可升级！%s\n\n' \
            "${C_BLUE}" "${LOCAL_VERSION:-unknown}" "${C_RESET}" "${C_YELLOW}" "${REMOTE_VERSION}" "${C_RESET}"
        if is_interactive && prompt_yes_no "发现新版本 v${REMOTE_VERSION}，是否立即升级 ${PROGRAM_NAME}?" "y"; then
            action_update
            return $?
        fi
    else
        printf '当前状态 : %s已安装 v%s (已是最新版本)%s\n\n' "${C_GREEN}" "${LOCAL_VERSION:-unknown}" "${C_RESET}"
    fi

    if ! is_interactive; then
        action_status
        return $?
    fi

    printf '请选择要执行的操作:\n'
    printf '  1) 检查并升级 %s (update)\n' "${PROGRAM_NAME}"
    printf '  2) 查看运行状态 (status)\n'
    printf '  3) 查看配置信息 (info)\n'
    printf '  4) 修改配置参数 (config)\n'
    printf '  5) 重启系统服务 (restart)\n'
    printf '  6) 查看运行日志 (logs)\n'
    printf '  7) 重新安装 (install)\n'
    printf '  8) 卸载服务与程序 (uninstall)\n'
    printf '  0) 退出\n\n'

    prompt_line "请输入序号 [0-8]" "2"
    case "${PROMPT_RESULT}" in
        1) action_update ;;
        2) action_status ;;
        3) action_info ;;
        4) action_config ;;
        5)
            if [ "${SVC_MGR}" != "none" ] && ! is_root; then
                prompt_root_escalation "重启系统服务 (${SERVICE_NAME})" "restart" "0"
            fi
            svc_control restart && log_ok "${SERVICE_NAME} 已重启。"
            ;;
        6) action_logs ;;
        7) FORCE_ACTION=1; action_install ;;
        8) action_uninstall ;;
        0|"") log_info "已退出。" ;;
        *) die "无效选项: ${PROMPT_RESULT}" ;;
    esac
}

show_help() {
    cat <<EOF
sixfrp 客户端 (${PROGRAM_NAME}) 多平台安装与服务管理脚本 (纯 POSIX sh)

用法:
  sh install-frppc.sh [命令] [参数...]
  ${CLI_NAME} [命令] [参数...]        # 管理命令工具 (不与 ${PROGRAM_NAME} 二进制重名)
  ${PROGRAM_NAME} -i <ID> -s <密钥> --rpc-url <URL>   # 直接前台运行二进制

管理命令 (${CLI_NAME}):
  (无参数)         交互式检测平台状态（支持非 root 启动），自动提示安装或提示升级
  install          安装 ${PROGRAM_NAME} 二进制、${CLI_NAME} 命令行工具并注册系统服务（非 root 运行时自动提示提权）
  update|upgrade   检查最新版本并提示升级 (支持 --url 指定归档包升级)
  check-update     仅检查是否存在新版本并提示升级（无需 root）
  uninstall        停止服务并卸载 ${PROGRAM_NAME} (加 --purge 同时删除配置和日志)
  start            启动 ${SERVICE_NAME} 系统服务
  stop             停止 ${SERVICE_NAME} 系统服务
  restart          重启 ${SERVICE_NAME} 系统服务
  status           查看 ${SERVICE_NAME} 服务运行状态与版本（支持非 root）
  enable           设置开机自启
  disable          取消开机自启
  info             显示当前客户端配置与服务信息摘要
  config           交互式或使用编辑器修改配置并重启服务
  logs             查看服务运行日志 (支持 -f 实时跟踪, -n <行数>)
  version          显示当前 ${PROGRAM_NAME} 与 ${CLI_NAME} 版本（无需 root）
  help             显示本帮助信息（无需 root）

安装 / 配置 / 升级常用选项:
  -i, --id <ID>                客户端 ID (或环境变量 FRPPC_ID)
  -s, --secret <SECRET>        客户端密钥 (或环境变量 FRPPC_SECRET)
      --rpc-url <URL>          Master 接入地址，如 wss://<master域名>/grpc-ws
      --install-dir <DIR>      安装目录 (默认: /usr/local/frppc)
      --bin-dir <DIR>          命令行工具安装目录 (默认: /usr/local/bin)
      --wait-mount <PATHS>     额外需等待挂载完成的目标磁盘路径 (多个用逗号或空格分隔)
      --enable-remote-shell    开启远程终端 PTY (默认开启)
      --disable-remote-shell   禁用远程终端 PTY
      --totp-secret <SECRET>   设置远程终端 TOTP 密钥
      --log-level <LEVEL>      日志级别: debug | info | warning | error (默认: info)
      --sync-interval <SEC>    周期同步间隔秒数 (默认: 30)
      --version <TAG>          指定安装版本 (如 v2.0.2，默认 latest)
      --nightly                使用 nightly 预发布通道
      --url <TAR_GZ_URL>       直接从指定 .tar.gz URL 升级/安装
      --service-manager <MGR>  指定服务管理类型 (systemd|initd|openrc|procd|launchd|freebsd-rcd|openbsd-rcd|none)
  -y, --yes                    非交互模式，自动确认提示
  -f, --force                  强制重新安装或升级 (在 logs 命令中表示实时跟随日志)
      --purge                  卸载时同时删除 .env 配置文件与日志目录

示例:
  # 普通用户或 root 直接运行，需要 root 时会自动提示提权安装系统服务
  sh install-frppc.sh

  # 一键安装 (有 systemd 自动安装 root systemd 服务并等待网络与目标磁盘加载)
  sh install-frppc.sh install -i <客户端ID> -s <密钥> --rpc-url wss://<域名>/grpc-ws -y

  # 指定安装在外挂磁盘或等待指定数据盘 /mnt/nas 挂载后再启动
  sh install-frppc.sh install -i <ID> -s <密钥> --rpc-url wss://<域名>/grpc-ws --wait-mount /mnt/nas -y
EOF
}

# ------------------------------------------------------------------------------
# Argument Parsing & Main Entry (wrapped in main() so curl | sh reads full file)
# ------------------------------------------------------------------------------
main() {
    init_colors

    # Preserve original arguments (excluding internal --elevate-env-file) for root re-exec
    SAVED_ARGS_QUOTED=""
    _skip_next=0
    for _orig_a in "$@"; do
        if [ "${_skip_next}" -eq 1 ]; then
            ELEVATE_ENV_FILE="${_orig_a}"
            _skip_next=0
            continue
        fi
        if [ "${_orig_a}" = "--elevate-env-file" ]; then
            _skip_next=1
            continue
        fi
        _qa=$(shell_quote "${_orig_a}")
        if [ -z "${SAVED_ARGS_QUOTED}" ]; then
            SAVED_ARGS_QUOTED="${_qa}"
        else
            SAVED_ARGS_QUOTED="${SAVED_ARGS_QUOTED} ${_qa}"
        fi
    done

    if [ -n "${ELEVATE_ENV_FILE}" ]; then
        load_elevate_env_file "${ELEVATE_ENV_FILE}"
    fi

    _action=""
    _cli_wait_seen=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --elevate-env-file)
                shift 2
                ;;
            install|uninstall|update|upgrade|check-update|start|stop|restart|status|enable|disable|info|config|logs|log|version|help)
                if [ -z "${_action}" ]; then
                    _action="$1"
                else
                    die "重复的子命令: $1 (已指定 ${_action})"
                fi
                shift
                ;;
            -v|--version)
                if [ -z "${_action}" ]; then
                    _action="version"
                    shift
                else
                    [ $# -ge 2 ] || die "$1 需要参数"
                    TARGET_VERSION="$2"
                    shift 2
                fi
                ;;
            -h|--help)
                _action="help"
                shift
                ;;
            -i|--id)
                [ $# -ge 2 ] || die "$1 需要指定客户端 ID"
                ARG_CLIENT_ID="$2"
                shift 2
                ;;
            -s|--secret)
                [ $# -ge 2 ] || die "$1 需要指定客户端密钥"
                ARG_CLIENT_SECRET="$2"
                shift 2
                ;;
            --rpc-url)
                [ $# -ge 2 ] || die "$1 需要指定 Master 接入地址"
                ARG_RPC_URL="$2"
                shift 2
                ;;
            --install-dir)
                [ $# -ge 2 ] || die "$1 需要指定目录路径"
                INSTALL_DIR="$2"
                EXPLICIT_INSTALL_DIR="1"
                shift 2
                ;;
            --bin-dir)
                [ $# -ge 2 ] || die "$1 需要指定目录路径"
                BIN_DIR="$2"
                EXPLICIT_BIN_DIR="1"
                shift 2
                ;;
            --wait-mount|--wait-mounts)
                [ $# -ge 2 ] || die "$1 需要指定磁盘挂载路径"
                EXPLICIT_WAIT_MOUNTS="1"
                if [ "${_cli_wait_seen}" -eq 0 ] || [ -z "${ARG_WAIT_MOUNTS}" ]; then
                    ARG_WAIT_MOUNTS="$2"
                    _cli_wait_seen=1
                else
                    ARG_WAIT_MOUNTS="${ARG_WAIT_MOUNTS} $2"
                fi
                shift 2
                ;;
            --enable-remote-shell)
                ARG_ENABLE_REMOTE_SHELL="true"
                shift
                ;;
            --disable-remote-shell)
                ARG_ENABLE_REMOTE_SHELL="false"
                shift
                ;;
            --totp-secret)
                [ $# -ge 2 ] || die "$1 需要指定 TOTP 密钥"
                ARG_TOTP_SECRET="$2"
                shift 2
                ;;
            --log-level)
                [ $# -ge 2 ] || die "$1 需要指定日志级别"
                ARG_LOG_LEVEL="$2"
                shift 2
                ;;
            --sync-interval)
                [ $# -ge 2 ] || die "$1 需要指定秒数"
                ARG_SYNC_INTERVAL="$2"
                shift 2
                ;;
            --nightly)
                CHANNEL="nightly"
                shift
                ;;
            --target-version)
                [ $# -ge 2 ] || die "$1 需要指定版本号"
                TARGET_VERSION="$2"
                shift 2
                ;;
            --url)
                [ $# -ge 2 ] || die "$1 需要指定归档 URL"
                DIRECT_ARCHIVE_URL="$2"
                shift 2
                ;;
            --service-manager)
                [ $# -ge 2 ] || die "$1 需要指定服务管理类型"
                ARG_SERVICE_MANAGER="$2"
                shift 2
                ;;
            --os)
                [ $# -ge 2 ] || die "$1 需要指定操作系统名"
                ARG_OS="$2"
                shift 2
                ;;
            --arch)
                [ $# -ge 2 ] || die "$1 需要指定架构名"
                ARG_ARCH="$2"
                shift 2
                ;;
            --no-self-update)
                SKIP_SELF_UPDATE="1"
                shift
                ;;
            -y|--yes)
                ASSUME_YES="1"
                shift
                ;;
            --force)
                FORCE_ACTION="1"
                shift
                ;;
            --follow)
                LOG_FOLLOW=1
                shift
                ;;
            -f)
                if [ "${_action}" = "logs" ] || [ "${_action}" = "log" ]; then
                    LOG_FOLLOW=1
                else
                    FORCE_ACTION="1"
                    LOG_FOLLOW=1
                fi
                shift
                ;;
            -n|--lines)
                [ $# -ge 2 ] || die "$1 需要指定行数"
                LOG_LINES="$2"
                shift 2
                ;;
            --purge)
                PURGE_DATA="1"
                shift
                ;;
            *)
                die "未知参数: $1 (使用 --help 查看帮助)"
                ;;
        esac
    done

    ORIG_ACTION="${_action}"

    case "${_action}" in
        "")
            interactive_entry
            ;;
        install)
            check_shell_update
            action_install
            ;;
        update|upgrade)
            check_shell_update
            action_update
            ;;
        check-update)
            action_check_update
            ;;
        uninstall)
            action_uninstall
            ;;
        info)
            action_info
            ;;
        config)
            action_config
            ;;
        logs|log)
            action_logs
            ;;
        status)
            action_status
            ;;
        version)
            action_version
            ;;
        start|stop|restart|enable|disable)
            detect_platform_all
            load_local_install_info
            if [ "${SVC_MGR}" != "none" ] && ! is_root; then
                prompt_root_escalation "执行系统服务操作 (${_action} ${SERVICE_NAME})" "${_action}" "0"
            fi
            svc_control "${_action}"
            ;;
        help)
            show_help
            ;;
    esac
}

main "$@"
