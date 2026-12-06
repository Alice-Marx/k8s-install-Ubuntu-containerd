# Kubernetes 安装脚本 - Ubuntu + containerd 国内优化版

![Platform](https://img.shields.io/badge/Platform-Ubuntu%2020.04%2B-orange?logo=ubuntu)
![Runtime](https://img.shields.io/badge/Runtime-containerd%201.6.39%2B-blue)
![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.33%2B-326ce5?logo=kubernetes)
![Network](https://img.shields.io/badge/Network-Calico%20v3.30-green)

专为 Ubuntu 打造的 Kubernetes 一键安装脚本，使用 containerd 作为容器运行时，针对中国大陆网络环境做了镜像加速。不用满世界找镜像，也不用反复拼 join 命令——Master 装好后，Worker 脚本直接给你生成好。

## 核心优势

🚀 **国内网络安装，少折腾镜像**

- 使用阿里云镜像仓库替代 Google 容器仓库
- Kubernetes、containerd 软件包优先走阿里云镜像
- 内置清华大学 Ubuntu/Ubuntu Ports 软件源
- Calico 清单和镜像也安排了国内加速地址

🔧 **新版本直接安排**

- 支持 Kubernetes v1.33+，默认解析最新稳定版
- 预装 containerd 1.6.39+，兼容 1.x 和 2.x 配置
- 默认使用 Calico v3.30 网络插件
- 自动启用 CRI 和 systemd cgroup

🔄 **Master、Worker 都照顾到了**

- Master 支持一键安装，也支持两步安装
- Worker 专用脚本自动生成，无需手工填写 join 命令
- 组件安装前自动检查，同版本不重复安装
- 检测到不同版本会及时停下，不擅自升级、降级或重置集群

## 📋 环境要求

| 项目 | 要求 |
| --- | --- |
| 操作系统 | Ubuntu 20.04+，使用 systemd |
| CPU / 内存 | Master 至少 2 CPU、2 GiB；节点建议 2 GiB 以上内存 |
| 架构 | amd64、arm64 |
| 网络 | 节点之间互通，可以访问国内镜像站 |
| 其他 | 主机名、MAC 地址和 product_uuid 不重复 |

目前支持单控制平面节点 + 多个 Worker。多 Master 高可用、离线安装、WSL 和容器内安装暂不支持。

## 🚀 Master 节点安装

### 1. 下载项目

```bash
git clone https://github.com/Alice-Marx/k8s-install-Ubuntu-containerd.git
cd k8s-install-Ubuntu-containerd
```

### 2. 修改配置

使用默认配置可以跳过这一步。需要指定 IP、网段或版本时，先复制配置文件：

```bash
cp config.env.example config.env
```

常用配置如下：

```bash
# latest：安装最新稳定版；也可以写成 v1.37 或完整的 v1.37.3
K8S_VERSION=latest

# 多网卡服务器建议填写 Master 内网 IP；留空则按默认路由自动识别
MASTER_IP=192.168.100.110

# 不要与节点网段、VPC、VPN 或办公网重叠
POD_SUBNET=192.168.0.0/16
SERVICE_SUBNET=10.96.0.0/12

# 留空安装仓库最新版，最低要求 1.6.39
CONTAINERD_VERSION=
CALICO_VERSION=v3.30.3
```

完整配置见 `config.env.example`。

### 3. 一键安装

```bash
sudo ./install.sh
```

喜欢把安装过程拆开看清楚，也可以分两步执行：

```bash
# 第一步：APT 镜像、内核参数、Swap、containerd
sudo ./01-prepare.sh

# 第二步：Kubernetes、Master 初始化、Calico、Worker 脚本
sudo ./02-install-master.sh
```

第一步会记录解析后的 Kubernetes 完整版本，第二步使用相同版本。生产环境建议在 `config.env` 中固定完整版本。

安装完成后检查：

```bash
kubectl get nodes -o wide
kubectl get pods -A
```

脚本会为 root 和调用 sudo 的用户配置 `~/.kube/config`。已有配置会备份为 `*.k8s-install.bak`。

只有一台机器也想跑普通 Pod？在 `config.env` 中加上：

```bash
ALLOW_MASTER_WORKLOADS=true
```

## 🤝 Worker 节点安装

Master 安装完成后，会在 `output/worker-join.sh` 生成 Worker 专用脚本。系统预配置、组件安装、join 参数都已经打包进去，不需要再复制整个项目。

### 1. 复制到 Worker

```bash
scp output/worker-join.sh <用户>@<Worker-IP>:/tmp/worker-join.sh
```

### 2. 执行安装

在 Worker 上运行：

```bash
sudo /tmp/worker-join.sh
```

回到 Master 检查：

```bash
kubectl get nodes -o wide
```

Worker 脚本中的 token 默认 24 小时过期。过期后在 Master 上重新执行 `sudo ./02-install-master.sh`，即可生成新脚本。该脚本包含敏感信息，不要提交到 Git 或公开发送。

## ⚙️ 安装过程

### 第一阶段：系统预配置

- ✅ 配置清华 Ubuntu/Ubuntu Ports 软件源
- ✅ 关闭 Swap，并备份原 `fstab`
- ✅ 加载 `overlay`、`br_netfilter` 内核模块
- ✅ 开启 IPv4 转发和网桥过滤
- 🐳 安装并配置 containerd，启用 CRI 和 systemd cgroup

### 第二阶段：Kubernetes 安装

- 📦 使用阿里云仓库安装 kubelet、kubeadm、kubectl
- 🚀 使用阿里云镜像仓库拉取控制平面镜像
- ✨ 初始化 Master 并配置 kubectl
- 🌐 安装 Calico，等待网络组件就绪
- 📜 自动生成 Worker 安装脚本

同版本组件和已初始化的节点会跳过对应步骤。检测到不同版本时脚本会停止，不会自动升级、降级或重置集群。

## 🇨🇳 国内镜像配置

| 内容 | 默认地址 |
| --- | --- |
| Kubernetes DEB 包 | `mirrors.aliyun.com/kubernetes-new` |
| Kubernetes 组件镜像 | `registry.aliyuncs.com/google_containers` |
| containerd.io | `mirrors.aliyun.com/docker-ce` |
| Ubuntu 软件包 | `mirrors.tuna.tsinghua.edu.cn` |
| Calico Operator 清单 | `ghfast.top`，失败时回退官方 Raw |
| Calico/Tigera 镜像 | `quay.m.daocloud.io` |
| Docker Hub 镜像 | `docker.m.daocloud.io`，可关闭 |

这里特别说明一下：ELRepo 只适用于 RHEL、CentOS 等 RPM 系统，不能用于 Ubuntu。因此项目使用清华 Ubuntu/Ubuntu Ports 源，没有为了“配置一样”而硬塞一个不兼容的 ELRepo 源。

不需要 Docker Hub 代理时，可以设置：

```bash
ENABLE_DOCKER_HUB_MIRROR=false
```

## 🔥 防火墙端口

脚本不会直接关闭 UFW、云防火墙或安全组，需要自行放行以下节点间流量：

| 节点 | 端口 | 用途 |
| --- | --- | --- |
| Master | TCP 6443 | Kubernetes API Server |
| Master | TCP 2379-2380 | etcd |
| 所有节点 | TCP 10250 | kubelet |
| Master | TCP 10257、10259 | controller-manager、scheduler |
| Worker | TCP 10256、30000-32767 | kube-proxy、NodePort |
| 所有节点 | UDP 4789 | Calico VXLAN |
| 所有节点 | TCP 5473 | Calico Typha |

## ❓ 常见问题

**Q：安装时下载失败怎么办？**

脚本会自动重试。仍然失败时，检查 DNS 和对应镜像站是否可访问；Calico 清单还会尝试官方备用地址。

**Q：节点一直 NotReady？**

先检查 Calico：

```bash
kubectl get pods -n calico-system -o wide
kubectl -n calico-system logs daemonset/calico-node --tail=100
```

同时确认 UDP 4789 已放行，Pod 网段没有与现有网络重叠。

**Q：Worker 无法加入集群？**

检查 Master 的 TCP 6443、Worker 与 Master 的时间同步，以及 token 是否过期。也可以查看 kubelet 日志：

```bash
sudo journalctl -u kubelet -n 100 --no-pager
```

**Q：可以重复执行安装脚本吗？**

可以。脚本会跳过同版本组件和已完成的初始化步骤。重复执行 `02-install-master.sh` 还会生成新的 Worker token，不会重新初始化 Master。

**Q：如何升级 Kubernetes？**

不要通过重复运行本脚本升级。请先备份 etcd，再按照 kubeadm 官方升级流程逐个次版本升级。kubelet、kubeadm、kubectl 和 containerd.io 默认已被 `apt-mark hold`，避免系统更新时意外升级。

## 📁 项目结构

```text
k8s-install-Ubuntu-containerd/
├── 01-prepare.sh           # 系统预配置
├── 02-install-master.sh    # Master 安装与 Worker 脚本生成
├── install.sh              # 一键安装入口
├── config.env.example      # 配置示例
├── lib/common.sh           # 公共函数
└── output/worker-join.sh   # 安装后生成，不提交到 Git
```

运行期配置和 Calico 清单保存在 `/etc/k8s-install/`。

---

## ⭐ 支持项目

如果这个项目帮你少折腾了一点时间，欢迎点个 **Star** 支持一下，也欢迎提交 Issue 和 PR，让脚本变得更好用！

<a href="https://star-history.com/#Alice-Marx/k8s-install-Ubuntu-containerd&Date">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=Alice-Marx/k8s-install-Ubuntu-containerd&type=Date&theme=dark" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=Alice-Marx/k8s-install-Ubuntu-containerd&type=Date" />
   <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=Alice-Marx/k8s-install-Ubuntu-containerd&type=Date" />
 </picture>
</a>
