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

write_kubeadm_config() {
  local config_file="${STATE_DIR}/kubeadm-config.yaml"
  install -d -m 0700 "$STATE_DIR"
  cat > "$config_file" <<EOF
apiVersion: kubeadm.k8s.io/v1beta4
kind: InitConfiguration
localAPIEndpoint:
  advertiseAddress: ${MASTER_IP}
  bindPort: ${APISERVER_PORT}
nodeRegistration:
  criSocket: unix:///var/run/containerd/containerd.sock
  imagePullPolicy: IfNotPresent
---
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
kubernetesVersion: ${K8S_VERSION}
imageRepository: ${IMAGE_REPOSITORY}
${CONTROL_PLANE_ENDPOINT:+controlPlaneEndpoint: ${CONTROL_PLANE_ENDPOINT}}
networking:
  dnsDomain: ${CLUSTER_DNS_DOMAIN}
  podSubnet: ${POD_SUBNET}
  serviceSubnet: ${SERVICE_SUBNET}
apiServer:
  certSANs:
    - 127.0.0.1
    - ${MASTER_IP}
---
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
cgroupDriver: systemd
EOF
  chmod 0600 "$config_file"
  KUBEADM_CONFIG=$config_file
}

configure_kubectl() {
  local user_home user_group
  install -d -m 0700 /root/.kube
  backup_file /root/.kube/config
  install -m 0600 /etc/kubernetes/admin.conf /root/.kube/config

  if [[ -n ${SUDO_USER:-} && ${SUDO_USER} != root ]]; then
    user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    user_group=$(id -gn "$SUDO_USER")
    [[ -n $user_home ]] || return 0
    install -d -m 0700 -o "$SUDO_USER" -g "$user_group" "${user_home}/.kube"
    backup_file "${user_home}/.kube/config"
    install -m 0600 -o "$SUDO_USER" -g "$user_group" /etc/kubernetes/admin.conf "${user_home}/.kube/config"
    success "已为 root 和 ${SUDO_USER} 配置 kubectl。"
  else
    success "已为 root 配置 kubectl。"
  fi
}

install_calico() {
  [[ $INSTALL_CALICO == true ]] || {
    warn "已跳过 Calico；安装其他 CNI 前，节点保持 NotReady 属于预期现象。"
    return 0
  }
  local manifest_dir="${STATE_DIR}/manifests"
  local operator_manifest="${manifest_dir}/tigera-operator-${CALICO_VERSION}.yaml"
  local custom_manifest="${manifest_dir}/calico-custom-resources.yaml"
  local operator_url="${CALICO_MANIFEST_BASE}/${CALICO_VERSION}/manifests/tigera-operator.yaml"
  local fallback_url="${CALICO_OFFICIAL_MANIFEST_BASE}/${CALICO_VERSION}/manifests/tigera-operator.yaml"
  install -d -m 0700 "$manifest_dir"

  download_file "$operator_url" "$operator_manifest" "$fallback_url"
  sed -i "s#quay.io/tigera/operator#${CALICO_IMAGE_REGISTRY}/tigera/operator#g" "$operator_manifest"
  kubectl --kubeconfig=/etc/kubernetes/admin.conf apply -f "$operator_manifest"
  kubectl --kubeconfig=/etc/kubernetes/admin.conf wait \
    --for=condition=Available --timeout=300s -n tigera-operator deployment/tigera-operator

  cat > "$custom_manifest" <<EOF
apiVersion: operator.tigera.io/v1
kind: Installation
metadata:
  name: default
spec:
  registry: ${CALICO_IMAGE_REGISTRY}/
  calicoNetwork:
    ipPools:
      - name: default-ipv4-ippool
        blockSize: 26
        cidr: ${POD_SUBNET}
        encapsulation: VXLANCrossSubnet
        natOutgoing: Enabled
        nodeSelector: all()
EOF
  chmod 0600 "$custom_manifest"
  kubectl --kubeconfig=/etc/kubernetes/admin.conf apply -f "$custom_manifest"

  local attempt=0
  until kubectl --kubeconfig=/etc/kubernetes/admin.conf -n calico-system get daemonset calico-node >/dev/null 2>&1; do
    ((attempt += 1))
    (( attempt < 60 )) || die "等待 Calico DaemonSet 创建超时，请检查 tigera-operator Pod 日志。"
    sleep 5
  done
  kubectl --kubeconfig=/etc/kubernetes/admin.conf -n calico-system \
    rollout status daemonset/calico-node --timeout=600s
  success "Calico ${CALICO_VERSION} 已就绪。"
}

generate_worker_script() {
  local join_command worker_file temporary
  join_command=$(kubeadm token create --ttl "$JOIN_TOKEN_TTL" --print-join-command)
  [[ $join_command == kubeadm\ join\ * ]] || die "生成 kubeadm join 命令失败。"

  install -d -m 0700 "$OUTPUT_DIR"
  worker_file="${OUTPUT_DIR}/worker-join.sh"
  temporary="${worker_file}.tmp"
  {
    printf '#!/usr/bin/env bash\nset -Eeuo pipefail\n\n'
    # shellcheck disable=SC2016
    printf 'SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)\n'
    printf 'K8S_VERSION=%q\n' "$K8S_VERSION"
    printf 'K8S_DEB_VERSION=%q\n' "${K8S_DEB_VERSION:-}"
    printf 'POD_SUBNET=%q\n' "$POD_SUBNET"
    printf 'SERVICE_SUBNET=%q\n' "$SERVICE_SUBNET"
    printf 'CLUSTER_DNS_DOMAIN=%q\n' "$CLUSTER_DNS_DOMAIN"
    printf 'IMAGE_REPOSITORY=%q\n' "$IMAGE_REPOSITORY"
    printf 'CALICO_VERSION=%q\n' "$CALICO_VERSION"
    printf 'K8S_APT_ROOT=%q\n' "$K8S_APT_ROOT"
    printf 'DOCKER_APT_ROOT=%q\n' "$DOCKER_APT_ROOT"
    printf 'DOCKER_OFFICIAL_APT_ROOT=%q\n' "$DOCKER_OFFICIAL_APT_ROOT"
    printf 'USE_TUNA_UBUNTU_MIRROR=%q\n' "$USE_TUNA_UBUNTU_MIRROR"
    printf 'UBUNTU_MIRROR=%q\n' "$UBUNTU_MIRROR"
    printf 'UBUNTU_PORTS_MIRROR=%q\n' "$UBUNTU_PORTS_MIRROR"
    printf 'CONTAINERD_VERSION=%q\n' "$CONTAINERD_VERSION"
    printf 'CONTAINERD_MIN_VERSION=%q\n' "$CONTAINERD_MIN_VERSION"
    printf 'DOCKER_HUB_MIRROR=%q\n' "$DOCKER_HUB_MIRROR"
    printf 'ENABLE_DOCKER_HUB_MIRROR=%q\n' "$ENABLE_DOCKER_HUB_MIRROR"
    printf 'ALLOW_LOW_RESOURCES=%q\n' "$ALLOW_LOW_RESOURCES"
    printf 'RESET_CONTAINERD_CONFIG=%q\n' "$RESET_CONTAINERD_CONFIG"
    printf 'MASTER_IP=\n'
    printf 'JOIN_COMMAND=%q\n' "$join_command"
    printf "trap 'on_error \"\$LINENO\" \"\$BASH_COMMAND\"' ERR\n\n"
    tail -n +2 "${SCRIPT_DIR}/lib/common.sh"
    cat <<'WORKER'

main() {
  prepare_node worker
  install_k8s_components
  sync_pause_image
  save_state

  if [[ -s /etc/kubernetes/kubelet.conf ]]; then
    success "此节点已加入集群，跳过 kubeadm join。"
  else
    local join_args
    read -r -a join_args <<< "$JOIN_COMMAND"
    "${join_args[@]}" --cri-socket unix:///var/run/containerd/containerd.sock
    success "Worker 节点加入完成。"
  fi

  printf '\n在 Master 上执行 kubectl get nodes -o wide 查看节点状态。\n'
}

main "$@"
WORKER
  } > "$temporary"
  chmod 0700 "$temporary"
  mv "$temporary" "$worker_file"
  success "Worker 专用安装脚本：${worker_file}"
  warn "加入令牌有效期为 ${JOIN_TOKEN_TTL}；该脚本含敏感令牌，请仅通过安全渠道复制。"
}

main() {
  require_root
  require_ubuntu
  load_state
  [[ -f ${STATE_DIR}/.prepared ]] || die "请先执行 sudo ${SCRIPT_DIR}/01-prepare.sh。"
  validate_config
  check_resources master
  install_k8s_components
  sync_pause_image
  save_state
  write_kubeadm_config

  export KUBECONFIG=/etc/kubernetes/admin.conf
  if [[ -s /etc/kubernetes/admin.conf ]]; then
    success "检测到已初始化的集群，跳过 kubeadm init。"
    kubectl get --request-timeout=15s --raw=/readyz >/dev/null || die "现有 API Server 未就绪，请先检查集群状态。"
  else
    if [[ -n $(find /etc/kubernetes/manifests -mindepth 1 -maxdepth 1 -type f -print -quit 2>/dev/null) ]]; then
      die "检测到残留的静态 Pod 清单但没有 admin.conf。请确认后手动清理，脚本不会自动 reset。"
    fi
    kubeadm config images pull --config "$KUBEADM_CONFIG"
    kubeadm init --config "$KUBEADM_CONFIG"
    success "Kubernetes 控制平面初始化完成。"
  fi

  configure_kubectl
  install_calico

  if [[ $INSTALL_CALICO == true ]]; then
    kubectl wait --for=condition=Ready --timeout=300s nodes --all
  fi
  if [[ $ALLOW_MASTER_WORKLOADS == true ]]; then
    kubectl taint nodes --all node-role.kubernetes.io/control-plane:NoSchedule- || true
  fi

  generate_worker_script
  printf '\n'
  success "Master 安装完成：Kubernetes ${K8S_VERSION}，containerd $(get_containerd_version)。"
  kubectl get nodes -o wide
  printf '\n将 %s/worker-join.sh 安全复制到 Worker，然后执行：\n  sudo ./worker-join.sh\n' "$OUTPUT_DIR"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
