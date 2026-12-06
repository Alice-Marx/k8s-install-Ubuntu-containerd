# k8s-install-Ubuntu-containerd

面向 **Ubuntu + containerd + 中国大陆网络** 的 Kubernetes  kubeadm 安装脚本。支持一键安装单 Master 集群，也支持严格的两步安装；Master 完成后自动生成可独立运行的 Worker 加入脚本。

## 特性

- **Kubernetes v1.33+**：默认从阿里云仓库索引解析最新稳定次版本和补丁版本，不依赖 Google 服务。
- **containerd 1.6.39+**：从阿里云 Docker CE 仓库安装最新版，兼容 containerd 1.x/2.x 配置，启用 `systemd` cgroup 和 CRI。
- **Calico v3.30**：默认安装 v3.30.3，使用 VXLAN CrossSubnet 模式。
- **国内镜像加速**：Kubernetes 软件包与控制平面镜像使用阿里云；Ubuntu 软件包使用清华镜像；Calico 清单和镜像分别使用加速地址与 DaoCloud 镜像。
- **幂等检查**：同版本组件、已初始化集群和已加入节点会跳过对应步骤；不会自动升级、降级或 reset 已有集群。
- **版本一致**：Worker 脚本内嵌 Master 的完整 Kubernetes 版本，避免分别解析“最新版”造成版本偏差。
- **安全默认值**：Kubernetes 与 containerd 软件包使用 `apt-mark hold`；Worker 令牌默认 24 小时过期，输出目录权限为 0700。

> “最新稳定版”在安装时实时解析，因此不在文档中写死版本号。生产环境建议先在 `config.env` 中指定完整版本，例如 `K8S_VERSION=v1.37.3`，并在测试环境验证后再部署。

## 支持范围

| 项目 | 支持情况 |
| --- | --- |
| 操作系统 | Ubuntu 20.04 及更新版本，需使用 systemd |
| 架构 | amd64、arm64 |
| 部署模型 | 单控制平面节点 + 多个 Worker；不自动部署多 Master 高可用 |
| 容器运行时 | containerd 1.6.39 或更新版本 |
| 网络插件 | Calico v3.30.x，默认 v3.30.3 |
| 网络 | IPv4；节点之间路由互通，主机名/MAC/product_uuid 唯一 |

不支持 WSL、容器内直接安装、Docker/cri-dockerd、离线安装或自动升级已有 Kubernetes 集群。

## 安装前检查

- Master 建议至少 **2 CPU、2 GiB 内存**；Worker 建议至少 **2 GiB 内存**。测试低配置环境可设置 `ALLOW_LOW_RESOURCES=true`。
- 默认 Pod 网段为 `192.168.0.0/16`，Service 网段为 `10.96.0.0/12`。如果与办公网、VPC、VPN 或节点网段重叠，必须先修改。
- 多网卡机器应在 `config.env` 中明确设置 `MASTER_IP` 为节点内网 IP。
- 脚本不会关闭 UFW、云防火墙或安全组。请按下表放行节点间流量。

| 节点/方向 | 端口 | 用途 |
| --- | --- | --- |
| Master | TCP 6443 | Kubernetes API Server |
| Master | TCP 2379-2380 | etcd，仅控制平面需要 |
| 所有节点 | TCP 10250 | kubelet API |
| Master | TCP 10257、10259 | controller-manager、scheduler |
| Worker | TCP 10256、30000-32767 | kube-proxy、NodePort 服务 |
| 所有节点 | UDP 4789 | Calico VXLAN |
| 所有节点 | TCP 5473 | Calico Typha |

单节点测试时，可设置 `ALLOW_MASTER_WORKLOADS=true` 移除控制平面污点，让普通 Pod 调度到 Master。

## 快速开始

### 1. 获取并配置

```bash
git clone https://github.com/<你的账号>/k8s-install-Ubuntu-containerd.git
cd k8s-install-Ubuntu-containerd
cp config.env.example config.env   # 可选：需要修改网段、版本或 IP 时执行
```

所有配置项都有默认值。至少应检查 `MASTER_IP`、`POD_SUBNET` 和 `SERVICE_SUBNET`。

### 2. Master：一键安装

```bash
sudo ./install.sh
```

等价于依次执行下面两个脚本。

### Master：两步安装

```bash
# 第一步：系统预配置、国内 APT 源、内核参数、关闭 swap、安装 containerd
sudo ./01-prepare.sh

# 第二步：安装 Kubernetes 组件、初始化 Master、安装 Calico、生成 Worker 脚本
sudo ./02-install-master.sh
```

第一步会把解析后的完整版本写入 `/etc/k8s-install/config.env`，第二步沿用该版本。重复运行 `02-install-master.sh` 不会重复初始化集群，但会生成一个新的 Worker 加入令牌。

安装完成后：

```bash
kubectl get nodes -o wide
kubectl get pods -A
```

脚本会为 `root` 以及调用 `sudo` 的用户写入 `~/.kube/config`，已有文件会备份为 `*.k8s-install.bak`。

### 3. Worker：自动预配置并加入

Master 会生成权限为 0700 的 `output/worker-join.sh`。将其安全复制到 Worker：

```bash
# 在 Master 上执行，替换用户和 Worker 地址
scp output/worker-join.sh <用户>@<Worker-IP>:/tmp/worker-join.sh

# 在 Worker 上执行
sudo /tmp/worker-join.sh
```

该脚本是独立文件，会完成系统预配置、containerd/Kubernetes 组件安装和 `kubeadm join`，不需要复制整个仓库。回到 Master 验证：

```bash
kubectl get nodes -o wide
```

> Worker 脚本包含加入令牌和 CA 证书哈希。不要提交到 Git、发到公共群聊或长期留存；过期后重新运行 Master 的 `02-install-master.sh` 即可生成新脚本。

## 国内镜像与 ELRepo 说明

| 内容 | 默认来源 |
| --- | --- |
| Kubernetes 最新版元数据、DEB 包 | `mirrors.aliyun.com/kubernetes-new` |
| kube-apiserver、kube-proxy、CoreDNS、pause 等 | `registry.aliyuncs.com/google_containers` |
| containerd.io | `mirrors.aliyun.com/docker-ce` |
| Ubuntu/Ubuntu Ports 软件包 | `mirrors.tuna.tsinghua.edu.cn` |
| Calico Operator 清单 | `ghfast.top` 加速地址，失败时回退官方 Raw |
| Calico/Tigera 镜像 | `quay.m.daocloud.io` |
| Docker Hub 普通镜像（可选） | `docker.m.daocloud.io` |

**ELRepo 不适用于 Ubuntu。** ELRepo 是面向 RHEL、CentOS、Rocky Linux 等 RPM 系统的仓库，把其内核包或源配置写入 Ubuntu 会破坏依赖关系。本项目因此内置清华 **Ubuntu/Ubuntu Ports** 源，而不是强行配置清华 ELRepo 源。

核心组件默认全部走国内镜像；只有 Calico 清单在主加速地址失败时回退官方地址。第三方镜像服务的可用性不由本项目保证，企业环境可将对应配置改为自己的 Harbor/APT 代理。

## 常用配置

```bash
# 固定 Kubernetes 次版本，由阿里云解析该次版本最新补丁
K8S_VERSION=v1.37

# 或固定完整补丁版本，确保所有节点完全一致
K8S_VERSION=v1.37.3

# 多网卡节点
MASTER_IP=10.0.0.10

# 修改 Pod 网段，避免与现有网络重叠
POD_SUBNET=172.20.0.0/16

# 不安装 Calico，稍后自行安装其他 CNI
INSTALL_CALICO=false

# 不使用 Docker Hub 镜像代理
ENABLE_DOCKER_HUB_MIRROR=false
```

完整选项见 `config.env.example`。`CONTAINERD_VERSION` 需要填写 APT 的完整包版本时才设置，一般留空即可。现有 containerd 配置若缺少必需字段，脚本会停止；确认要重新生成时设置 `RESET_CONTAINERD_CONFIG=true`，原文件仍会备份。

## 重复执行与升级策略

- 已安装且版本相同的 kubeadm/kubelet/kubectl：跳过安装并保持 hold。
- 已安装但版本不同：停止并提示，不自动升降级。
- 已存在 `/etc/kubernetes/admin.conf`：跳过 `kubeadm init`，但检查 API Server 就绪状态。
- 已存在 `/etc/kubernetes/kubelet.conf` 的 Worker：跳过 `kubeadm join`。
- containerd、APT、`fstab`、kubectl 配置：保留备份或进行幂等更新。

Kubernetes 升级不能简单等同于重新运行安装脚本。请按官方 kubeadm 升级流程逐次版本升级，并先备份 etcd。解除 hold 或升级软件包前应制定回滚方案。

## 故障排查

```bash
# 节点与系统组件
sudo systemctl status containerd kubelet
sudo journalctl -u containerd -n 100 --no-pager
sudo journalctl -u kubelet -n 100 --no-pager
sudo crictl info
sudo crictl ps -a

# Kubernetes 与 Calico
kubectl get nodes -o wide
kubectl get pods -A -o wide
kubectl -n tigera-operator logs deployment/tigera-operator
kubectl -n calico-system logs daemonset/calico-node --tail=100

# 预检（不会执行初始化）
sudo kubeadm init phase preflight --config /etc/k8s-install/kubeadm-config.yaml
```

常见问题：

- **节点一直 NotReady**：检查 Calico Pod、UDP 4789、Pod 网段是否与现有网络冲突。
- **镜像拉取失败**：执行 `sudo crictl images`，检查对应镜像服务及 DNS；必要时改用企业镜像仓库。
- **API Server 无法访问**：检查 Master TCP 6443、云安全组以及 `MASTER_IP` 是否填写正确。
- **Worker join 提示令牌过期**：重新运行 Master 的 `02-install-master.sh` 生成新脚本。
- **检测到旧集群残留**：脚本会停止而不会自动清理。确认数据不再需要后，按 kubeadm 官方流程手动 reset 和清理。

## 文件结构

```text
.
├── 01-prepare.sh          # Master 第一步：节点预配置
├── 02-install-master.sh   # Master 第二步：组件、集群、Calico、Worker 脚本
├── install.sh             # 一键/分步入口
├── config.env.example     # 可覆盖配置
├── lib/common.sh          # 公共函数，同时内嵌进 Worker 脚本
└── output/worker-join.sh  # 运行后生成，已被 Git 忽略
```

运行期配置与清单位于 `/etc/k8s-install/`，其中可能包含敏感信息，不应开放普通用户读取。
