#!/usr/bin/env bash

: "${K8S_VERSION:=latest}"
: "${MINIMUM_K8S_MINOR:=33}"
: "${CONTAINERD_MIN_VERSION:=1.6.39}"
: "${CONTAINERD_VERSION:=}"
: "${CALICO_VERSION:=v3.30.3}"
: "${INSTALL_CALICO:=true}"
: "${POD_SUBNET:=192.168.0.0/16}"
: "${SERVICE_SUBNET:=10.96.0.0/12}"
: "${CLUSTER_DNS_DOMAIN:=cluster.local}"
: "${IMAGE_REPOSITORY:=registry.aliyuncs.com/google_containers}"
: "${K8S_APT_ROOT:=https://mirrors.aliyun.com/kubernetes-new/core/stable}"
: "${DOCKER_APT_ROOT:=https://mirrors.aliyun.com/docker-ce/linux/ubuntu}"
: "${DOCKER_OFFICIAL_APT_ROOT:=https://download.docker.com/linux/ubuntu}"
: "${TUNA_MIRROR:=https://mirrors.tuna.tsinghua.edu.cn}"
: "${UBUNTU_MIRROR:=${TUNA_MIRROR}/ubuntu}"
: "${UBUNTU_PORTS_MIRROR:=${TUNA_MIRROR}/ubuntu-ports}"
: "${USE_TUNA_UBUNTU_MIRROR:=true}"
: "${CALICO_MANIFEST_BASE:=https://ghfast.top/https://raw.githubusercontent.com/projectcalico/calico}"
: "${CALICO_OFFICIAL_MANIFEST_BASE:=https://raw.githubusercontent.com/projectcalico/calico}"
: "${CALICO_IMAGE_REGISTRY:=quay.m.daocloud.io}"
: "${DOCKER_HUB_MIRROR:=https://docker.m.daocloud.io}"
: "${ENABLE_DOCKER_HUB_MIRROR:=true}"
: "${MASTER_IP:=}"
: "${CONTROL_PLANE_ENDPOINT:=}"
: "${APISERVER_PORT:=6443}"
: "${JOIN_TOKEN_TTL:=24h}"
: "${ALLOW_MASTER_WORKLOADS:=false}"
: "${ALLOW_LOW_RESOURCES:=false}"
: "${RESET_CONTAINERD_CONFIG:=false}"
: "${DOWNLOAD_RETRIES:=3}"
: "${CURL_CONNECT_TIMEOUT:=10}"
: "${CURL_MAX_TIME:=180}"
: "${STATE_DIR:=/etc/k8s-install}"
: "${STATE_FILE:=${STATE_DIR}/config.env}"
: "${OUTPUT_DIR:=${SCRIPT_DIR}/output}"
: "${PAUSE_IMAGE:=${IMAGE_REPOSITORY}/pause:3.10}"

if [[ -t 1 ]]; then
  COLOR_BLUE=$'\033[1;34m'
  COLOR_GREEN=$'\033[1;32m'
  COLOR_YELLOW=$'\033[1;33m'
  COLOR_RED=$'\033[1;31m'
  COLOR_RESET=$'\033[0m'
else
  COLOR_BLUE=''
  COLOR_GREEN=''
  COLOR_YELLOW=''
  COLOR_RED=''
  COLOR_RESET=''
fi

log() { printf '%s[INFO]%s %s\n' "$COLOR_BLUE" "$COLOR_RESET" "$*"; }
success() { printf '%s[OK]%s %s\n' "$COLOR_GREEN" "$COLOR_RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$COLOR_YELLOW" "$COLOR_RESET" "$*" >&2; }
die() { printf '%s[ERROR]%s %s\n' "$COLOR_RED" "$COLOR_RESET" "$*" >&2; exit 1; }

on_error() {
  local line=$1
  local command=$2
  printf '%s[ERROR]%s 第 %s 行执行失败：%s\n' "$COLOR_RED" "$COLOR_RESET" "$line" "$command" >&2
}

require_root() {
  [[ ${EUID} -eq 0 ]] || die "请使用 root 运行，或执行：sudo $0"
}

require_ubuntu() {
  [[ -r /etc/os-release ]] || die "无法识别操作系统。"
  # shellcheck disable=SC1091
  source /etc/os-release
  [[ ${ID:-} == ubuntu ]] || die "仅支持 Ubuntu，当前系统为 ${ID:-unknown}。ELRepo 是 RHEL 系仓库，不能用于 Ubuntu。"
  dpkg --compare-versions "${VERSION_ID}" ge 20.04 || die "仅支持 Ubuntu 20.04 及更新版本。"
  [[ -d /run/systemd/system ]] || die "未检测到运行中的 systemd，不支持 WSL 或容器内直接安装。"
  command -v apt-get >/dev/null || die "未找到 apt-get。"
  DPKG_ARCH=$(dpkg --print-architecture)
  [[ $DPKG_ARCH == amd64 || $DPKG_ARCH == arm64 ]] || die "当前仅支持 amd64/arm64，检测到 ${DPKG_ARCH}。"
  export DPKG_ARCH VERSION_CODENAME
}

backup_file() {
  local file=$1
  if [[ -f $file && ! -e ${file}.k8s-install.bak ]]; then
    cp -a "$file" "${file}.k8s-install.bak"
  fi
}

retry() {
  local attempt=1
  local status=0
  while (( attempt <= DOWNLOAD_RETRIES )); do
    if "$@"; then
      return 0
    fi
    status=$?
    warn "命令失败（${attempt}/${DOWNLOAD_RETRIES}），稍后重试：$*"
    sleep $(( attempt * 3 ))
    ((attempt += 1))
  done
  return "$status"
}

download_file() {
  local url=$1
  local destination=$2
  local fallback=${3:-}
  local temporary="${destination}.tmp"

  mkdir -p "$(dirname "$destination")"
  rm -f "$temporary"
  if retry curl -fsSL --connect-timeout "$CURL_CONNECT_TIMEOUT" --max-time "$CURL_MAX_TIME" \
    --retry 2 --retry-delay 2 -o "$temporary" "$url"; then
    [[ -s $temporary ]] || die "下载内容为空：${url}"
  elif [[ -n $fallback ]]; then
    warn "主下载地址失败，尝试备用地址：${fallback}"
    retry curl -fsSL --connect-timeout "$CURL_CONNECT_TIMEOUT" --max-time "$CURL_MAX_TIME" \
      --retry 2 --retry-delay 2 -o "$temporary" "$fallback" || die "下载失败：${url}"
    [[ -s $temporary ]] || die "下载内容为空：${fallback}"
  else
    die "下载失败：${url}"
  fi
  mv "$temporary" "$destination"
}

apt_update() {
  retry env DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=3 update
}

apt_install() {
  retry env DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=3 install -y "$@"
}

configure_ubuntu_mirror() {
  [[ $USE_TUNA_UBUNTU_MIRROR == true ]] || return 0
  local file
  for file in /etc/apt/sources.list /etc/apt/sources.list.d/ubuntu.sources; do
    [[ -f $file ]] || continue
    backup_file "$file"
    sed -i -E \
      -e "s#https?://([a-z]{2}\.)?(archive|security)\.ubuntu\.com/ubuntu/?#${UBUNTU_MIRROR%/}/#g" \
      -e "s#https?://ports\.ubuntu\.com/ubuntu-ports/?#${UBUNTU_PORTS_MIRROR%/}/#g" "$file"
  done
  log "Ubuntu 软件包使用清华大学镜像；ELRepo 仅适用于 RHEL 系，未在 Ubuntu 上配置。"
}

install_base_packages() {
  configure_ubuntu_mirror
  apt_update
  apt_install ca-certificates curl gnupg apt-transport-https lsb-release \
    socat conntrack ipset ebtables ethtool
  install -d -m 0755 /etc/apt/keyrings
}

disable_swap() {
  swapoff -a
  if [[ -f /etc/fstab ]]; then
    backup_file /etc/fstab
    sed -i -E '/^[[:space:]]*[^#[:space:]].*[[:space:]]swap[[:space:]]/s/^[[:space:]]*/# Disabled by k8s-install: /' /etc/fstab
  fi
}

configure_kernel() {
  install -d -m 0755 /etc/modules-load.d /etc/sysctl.d
  cat > /etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF
  modprobe overlay
  modprobe br_netfilter
  cat > /etc/sysctl.d/99-kubernetes-cri.conf <<'EOF'
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward = 1
EOF
  sysctl --system >/dev/null
}

check_resources() {
  local role=${1:-worker}
  local cpus memory_mb
  cpus=$(nproc)
  memory_mb=$(awk '/MemTotal/ {printf "%d", $2 / 1024}' /proc/meminfo)
  if [[ $ALLOW_LOW_RESOURCES == true ]]; then
    warn "已允许低资源配置：${cpus} CPU，${memory_mb} MiB 内存。"
    return 0
  fi
  if [[ $role == master ]] && (( cpus < 2 )); then
    die "Master 至少需要 2 CPU；测试环境可在 config.env 设置 ALLOW_LOW_RESOURCES=true。"
  fi
  if (( memory_mb < 1800 )); then
    die "节点建议至少 2 GiB 内存，当前 ${memory_mb} MiB；测试环境可设置 ALLOW_LOW_RESOURCES=true。"
  fi
}

detect_primary_ip() {
  [[ -n $MASTER_IP ]] || MASTER_IP=$(ip -4 route get 1.0.0.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i == "src") {print $(i+1); exit}}')
  [[ -n $MASTER_IP ]] || MASTER_IP=$(hostname -I | awk '{print $1}')
  [[ $MASTER_IP =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "无法自动识别节点 IP，请在 config.env 设置 MASTER_IP。"
}

validate_config() {
  [[ $INSTALL_CALICO == true || $INSTALL_CALICO == false ]] || die "INSTALL_CALICO 只能为 true 或 false。"
  [[ $POD_SUBNET =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || die "POD_SUBNET 格式无效。"
  [[ $SERVICE_SUBNET =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || die "SERVICE_SUBNET 格式无效。"
  [[ $CALICO_VERSION =~ ^v3\.30\.[0-9]+$ ]] || die "此脚本默认适配 Calico v3.30.x，请检查 CALICO_VERSION。"
  [[ $JOIN_TOKEN_TTL =~ ^[0-9]+h$ ]] || die "JOIN_TOKEN_TTL 使用小时格式，例如 24h。"
  detect_primary_ip
}

resolve_latest_patch() {
  local minor=$1
  local temporary latest_deb
  temporary=$(mktemp)
  download_file "${K8S_APT_ROOT}/${minor}/deb/Packages.gz" "$temporary"
  latest_deb=$(gzip -dc "$temporary" | awk '
    $1 == "Package:" { wanted = ($2 == "kubelet") }
    wanted && $1 == "Version:" { print $2 }
  ' | sort -V | tail -n 1)
  rm -f "$temporary"
  [[ $latest_deb =~ ^1\.[0-9]+\.[0-9]+- ]] || die "无法从阿里云 ${minor} 仓库解析最新补丁版本。"
  K8S_DEB_VERSION=$latest_deb
  K8S_VERSION="v${latest_deb%%-*}"
}

resolve_kubernetes_version() {
  local index minor
  if [[ $K8S_VERSION =~ ^v1\.[0-9]+\.[0-9]+$ ]]; then
    :
  else
    if [[ $K8S_VERSION == latest ]]; then
      index=$(mktemp)
      download_file "${K8S_APT_ROOT}/" "$index"
      minor=$(sed -n 's/.*href="\(v[0-9][0-9.]*\)\/".*/\1/p' "$index" | sort -Vu | tail -n 1)
      rm -f "$index"
      [[ $minor =~ ^v1\.[0-9]+$ ]] || die "无法从阿里云仓库解析 Kubernetes 最新稳定版。"
    elif [[ $K8S_VERSION =~ ^v1\.[0-9]+$ ]]; then
      minor=$K8S_VERSION
    else
      die "K8S_VERSION 应为 latest、v1.37 或 v1.37.3 这类格式。"
    fi
    resolve_latest_patch "$minor"
  fi
  local actual_minor=${K8S_VERSION#v1.}
  actual_minor=${actual_minor%%.*}
  (( actual_minor >= MINIMUM_K8S_MINOR )) || die "Kubernetes 必须为 v1.${MINIMUM_K8S_MINOR} 或更新版本。"
  export K8S_VERSION
  log "目标 Kubernetes 版本：${K8S_VERSION}"
}

get_containerd_version() {
  containerd --version 2>/dev/null | awk '{print $3}' | sed -E 's/^v//; s/-.*$//'
}

install_containerd() {
  local installed=''
  if command -v containerd >/dev/null; then
    installed=$(get_containerd_version)
  fi
  if [[ -n $installed ]] && dpkg --compare-versions "$installed" ge "$CONTAINERD_MIN_VERSION"; then
    success "containerd ${installed} 已安装，跳过软件包安装。"
  else
    if [[ -n $installed ]]; then
      warn "containerd ${installed} 低于要求的 ${CONTAINERD_MIN_VERSION}，将从阿里云 Docker CE 仓库升级。"
    fi
    local key_tmp
    key_tmp=$(mktemp)
    download_file "${DOCKER_APT_ROOT}/gpg" "$key_tmp" "${DOCKER_OFFICIAL_APT_ROOT}/gpg"
    gpg --dearmor --batch --yes -o /etc/apt/keyrings/docker.gpg "$key_tmp"
    rm -f "$key_tmp"
    chmod 0644 /etc/apt/keyrings/docker.gpg
    cat > /etc/apt/sources.list.d/docker.list <<EOF
deb [arch=${DPKG_ARCH} signed-by=/etc/apt/keyrings/docker.gpg] ${DOCKER_APT_ROOT} ${VERSION_CODENAME} stable
EOF
    apt_update
    if [[ -n $CONTAINERD_VERSION ]]; then
      apt_install "containerd.io=${CONTAINERD_VERSION}"
    else
      apt_install containerd.io
    fi
  fi
  command -v containerd >/dev/null || die "containerd 安装失败。"
  installed=$(get_containerd_version)
  dpkg --compare-versions "$installed" ge "$CONTAINERD_MIN_VERSION" || \
    die "containerd ${installed} 低于 ${CONTAINERD_MIN_VERSION}，请检查镜像仓库或设置 CONTAINERD_VERSION。"
  if dpkg-query -W -f='${Status}' containerd.io 2>/dev/null | grep -q 'install ok installed'; then
    apt-mark hold containerd.io >/dev/null
  fi
  success "containerd 版本：${installed}"
}

configure_containerd() {
  local pause_image=${1:-$PAUSE_IMAGE}
  local version major config=/etc/containerd/config.toml
  version=$(get_containerd_version)
  major=${version%%.*}
  install -d -m 0755 /etc/containerd

  if [[ $RESET_CONTAINERD_CONFIG == true || ! -s $config ]]; then
    [[ ! -s $config ]] || backup_file "$config"
    containerd config default > "${config}.tmp"
    install -m 0644 "${config}.tmp" "$config"
    rm -f "${config}.tmp"
  else
    backup_file "$config"
  fi

  grep -q 'SystemdCgroup' "$config" || die "现有 containerd 配置缺少 SystemdCgroup；请备份后设置 RESET_CONTAINERD_CONFIG=true 重新生成。"
  sed -i -E \
    -e '/disabled_plugins/ { s/,[[:space:]]*"cri"//g; s/"cri"[[:space:]]*,?[[:space:]]*//g; }' \
    -e 's#^([[:space:]]*)SystemdCgroup[[:space:]]*=.*#\1SystemdCgroup = true#' \
    -e 's#^([[:space:]]*)config_path[[:space:]]*=.*#\1config_path = "/etc/containerd/certs.d"#' "$config"

  if (( major >= 2 )); then
    grep -qE '^[[:space:]]*sandbox[[:space:]]*=' "$config" || die "containerd 2.x 配置缺少 sandbox 项；请设置 RESET_CONTAINERD_CONFIG=true。"
    sed -i -E "s#^([[:space:]]*)sandbox[[:space:]]*=.*#\1sandbox = \"${pause_image}\"#" "$config"
  else
    grep -qE '^[[:space:]]*sandbox_image[[:space:]]*=' "$config" || die "containerd 1.x 配置缺少 sandbox_image 项；请设置 RESET_CONTAINERD_CONFIG=true。"
    sed -i -E "s#^([[:space:]]*)sandbox_image[[:space:]]*=.*#\1sandbox_image = \"${pause_image}\"#" "$config"
  fi

  if [[ $ENABLE_DOCKER_HUB_MIRROR == true ]]; then
    install -d -m 0755 /etc/containerd/certs.d/docker.io
    cat > /etc/containerd/certs.d/docker.io/hosts.toml <<EOF
server = "https://docker.io"

[host."${DOCKER_HUB_MIRROR}"]
  capabilities = ["pull", "resolve"]
  override_path = true
EOF
  fi

  containerd config dump >/dev/null || die "containerd 配置校验失败，备份位于 ${config}.k8s-install.bak。"
  systemctl enable containerd >/dev/null
  systemctl restart containerd
  systemctl is-active --quiet containerd || die "containerd 服务启动失败，请执行 journalctl -u containerd 查看日志。"
  success "containerd 已启用 systemd cgroup，sandbox 镜像为 ${pause_image}。"
}

configure_kubernetes_repository() {
  local minor=${K8S_VERSION%.*}
  local key_tmp
  key_tmp=$(mktemp)
  download_file "${K8S_APT_ROOT}/${minor}/deb/Release.key" "$key_tmp"
  gpg --dearmor --batch --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg "$key_tmp"
  rm -f "$key_tmp"
  chmod 0644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg
  cat > /etc/apt/sources.list.d/kubernetes.list <<EOF
deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] ${K8S_APT_ROOT}/${minor}/deb/ /
EOF
  apt_update
}

install_k8s_components() {
  local installed=''
  if command -v kubeadm >/dev/null; then
    installed=$(kubeadm version -o short 2>/dev/null || true)
  fi
  if [[ -n $installed ]]; then
    [[ $installed == "$K8S_VERSION" ]] || die "已安装 kubeadm ${installed}，与目标 ${K8S_VERSION} 不同。为避免自动升降级，脚本已停止。"
    if ! command -v kubelet >/dev/null || ! command -v kubectl >/dev/null; then
      die "Kubernetes 组件不完整，请先修复现有安装。"
    fi
    success "Kubernetes ${installed} 组件已安装，跳过软件包安装。"
  else
    configure_kubernetes_repository
    if [[ -z ${K8S_DEB_VERSION:-} ]]; then
      K8S_DEB_VERSION=$(apt-cache madison kubelet | awk -v version="${K8S_VERSION#v}" 'index($3, version "-") == 1 {print $3; exit}')
    fi
    [[ -n ${K8S_DEB_VERSION:-} ]] || die "阿里云仓库尚未同步 ${K8S_VERSION}，请稍后重试或指定已同步的补丁版本。"
    local package package_version
    for package in kubelet kubeadm kubectl; do
      package_version=$(dpkg-query -W -f='${Version}' "$package" 2>/dev/null || true)
      if [[ -n $package_version && $package_version != "$K8S_DEB_VERSION" ]]; then
        die "已安装 ${package}=${package_version}，与目标 ${K8S_DEB_VERSION} 不同。为避免自动升降级，脚本已停止。"
      fi
    done
    apt_install "kubelet=${K8S_DEB_VERSION}" "kubeadm=${K8S_DEB_VERSION}" "kubectl=${K8S_DEB_VERSION}"
  fi
  [[ $(kubeadm version -o short) == "$K8S_VERSION" ]] || die "Kubernetes 组件安装后版本校验失败。"
  apt-mark hold kubelet kubeadm kubectl >/dev/null
  systemctl enable --now kubelet
  cat > /etc/crictl.yaml <<'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
debug: false
EOF
  success "kubeadm/kubelet/kubectl ${K8S_VERSION} 已就绪并锁定版本。"
}

sync_pause_image() {
  local pause_image
  pause_image=$(kubeadm config images list --kubernetes-version="$K8S_VERSION" \
    --image-repository="$IMAGE_REPOSITORY" | awk '/\/pause:/ {print; exit}')
  [[ -n $pause_image ]] || die "无法从 kubeadm 获取 pause 镜像版本。"
  PAUSE_IMAGE=$pause_image
  configure_containerd "$PAUSE_IMAGE"
}

save_state() {
  install -d -m 0700 "$STATE_DIR"
  {
    printf 'K8S_VERSION=%q\n' "$K8S_VERSION"
    printf 'K8S_DEB_VERSION=%q\n' "${K8S_DEB_VERSION:-}"
    printf 'POD_SUBNET=%q\n' "$POD_SUBNET"
    printf 'SERVICE_SUBNET=%q\n' "$SERVICE_SUBNET"
    printf 'CLUSTER_DNS_DOMAIN=%q\n' "$CLUSTER_DNS_DOMAIN"
    printf 'IMAGE_REPOSITORY=%q\n' "$IMAGE_REPOSITORY"
    printf 'MASTER_IP=%q\n' "$MASTER_IP"
    printf 'CONTROL_PLANE_ENDPOINT=%q\n' "$CONTROL_PLANE_ENDPOINT"
    printf 'APISERVER_PORT=%q\n' "$APISERVER_PORT"
    printf 'CALICO_VERSION=%q\n' "$CALICO_VERSION"
    printf 'PAUSE_IMAGE=%q\n' "$PAUSE_IMAGE"
  } > "${STATE_FILE}.tmp"
  chmod 0600 "${STATE_FILE}.tmp"
  mv "${STATE_FILE}.tmp" "$STATE_FILE"
  touch "${STATE_DIR}/.prepared"
}

load_state() {
  if [[ -r $STATE_FILE ]]; then
    # shellcheck disable=SC1090
    source "$STATE_FILE"
  fi
}

prepare_node() {
  local role=${1:-worker}
  require_root
  require_ubuntu
  validate_config
  check_resources "$role"
  install_base_packages
  resolve_kubernetes_version
  disable_swap
  configure_kernel
  install_containerd
  configure_containerd
  save_state
  success "节点系统预配置完成。"
}
