#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ -f ${SCRIPT_DIR}/config.env ]]; then
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/config.env"
fi
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/common.sh"
trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR

load_state
require_root
require_ubuntu
prepare_node master

success "第一步完成。继续执行：sudo ${SCRIPT_DIR}/02-install-master.sh"
