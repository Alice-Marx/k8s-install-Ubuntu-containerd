#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ACTION=${1:-master}

case "$ACTION" in
  prepare)
    exec "${SCRIPT_DIR}/01-prepare.sh"
    ;;
  master)
    "${SCRIPT_DIR}/01-prepare.sh"
    exec "${SCRIPT_DIR}/02-install-master.sh"
    ;;
  *)
    printf '用法：sudo %s [prepare|master]\n' "$0" >&2
    printf '  prepare  仅执行系统预配置\n  master   一键安装 Master（默认）\n' >&2
    exit 2
    ;;
esac
