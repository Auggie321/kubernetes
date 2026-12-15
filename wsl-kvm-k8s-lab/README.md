# WSL2-KVM-K8s-Lab

在 Windows **WSL2** 内部基于 **QEMU/KVM + libvirt + Ansible** 一键部署 **Debian 13 (Trixie) 生产级 Kubernetes 实验集群**（支持 **3 节点集群** 与 **All-in-One 单节点** 双模式），作为 **Vagrant 的轻量、高速、零大文件替代方案**。

---

## 1. 集群模式与默认规格

| 模式 | 一键命令 | 节点列表 | 默认静态 IP | 规格（CPU / 内存 / 根分区 `/`） | 调度策略 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`multi`**（默认 3 节点） | `make up` | `k8s-cp-01`<br>`k8s-wk-01`<br>`k8s-wk-02` | `192.168.240.11`<br>`192.168.240.21`<br>`192.168.240.22` | `2C / 4G / 100G`<br>`2C / 6G / 100G`<br>`2C / 6G / 100G` | 标准分离（Control Plane 保留污点，业务跑在 Worker） |
| **`allinone`**（单节点） | `make up-allinone` | `k8s-allinone` | `192.168.240.11` | `4C / 12G / 150G` | 自动去除 `control-plane` 污点，全量资源可调度业务 |

---

## 2. 核心技术栈与特性一览

| 维度 | 默认方案 | 可选扩展（`config.env`） | 核心亮点 |
| :--- | :--- | :--- | :--- |
| **节点系统** | Debian 13 (`trixie`) `genericcloud` | 自定义镜像 URL | CoW 差分盘 20 秒克隆，自动扩容占满根分区 `/` |
| **Kubernetes** | `K8S_VERSION="latest"`（最新稳定版 `v1.37`） | `1.37` / `1.36` / `1.35` | 对接官方 `pkgs.k8s.io` 源，原版 `kubeadm` 引导 |
| **私有证书** | **50 年自定义 PKI**（`18250` 天） | `CERT_VALIDITY_DAYS` | OpenSSL 预签发 + `cluster-signing-duration=438000h`，免每年续签 |
| **容器运行时** | **`containerd`**（纯 cgroup v2） | — | 自动启用 `SystemdCgroup = true` 并修复 Debian 13 `/opt/cni/bin` |
| **CNI 网络** | **`Cilium`**（eBPF + 原生 L2 LB） | `CNI_PLUGIN="calico"` | 替代 kube-proxy、省掉 MetalLB；切 Calico 时自动配 MetalLB L2 |
| **业务暴露** | **`Envoy Gateway`**（Gateway API） | `ENABLE_ENVOY_GATEWAY` | 自动从 L2 池获取独立 VIP（`192.168.240.200`） |
| **持久化存储** | **`local-path-provisioner`**（RWO） | `STORAGE_BACKEND="nfs"` | 极简 20MB 零依赖；切 `nfs` 支持内置数据盘 NFS 或外部 NAS（RWX） |
| **监控与工具** | `metrics-server` + **Helm 4** | `HELM_VERSION="3"` / `ENABLE_HUBBLE=true` | 默认 **Helm v4.x**，支持一键切换 **Helm v3** 或指定版本，零污染系统 |
| **网络与代理** | 独立 `k8sbr0` + 默认直连 | `UPSTREAM_PROXY="http/socks5://..."` | **完全免疫 WiFi / DHCP 切换**；开启代理时自动启 `gost` 网关中转 |
| **开源与隐私** | 零大文件 / 零硬编码密钥 | `offline_pack/` 本地加速 | SSH 密钥、`kubeconfig` 动态生成于 `.runtime/`，双重 `.gitignore` 防泄露 |

---

## 3. 架构与网络规划

```text
Windows 宿主机（默认零污染；按需执行 win-connect.ps1 添加临时内存路由）
  │  [可选] 宿主机代理 (如 127.0.0.1:10800)
  ▼
WSL2 (NAT 模式, 开启 /dev/kvm)
  ├── .runtime/venv (Ansible) + .runtime/bin (kubectl, Helm 4)
  ├── [可选] gost 网关中转 (192.168.240.1:8888 -> 宿主机代理)
  └── libvirt 私有网桥 k8sbr0 (192.168.240.0/24，完全脱离物理 WiFi/DHCP)
        ├── 3 节点模式 : k8s-cp-01 (.11) + k8s-wk-01 (.21) + k8s-wk-02 (.22)
        └── 单节点模式 : k8s-allinone (.11)
              └── LoadBalancer VIP 池 : 192.168.240.200 – 192.168.240.220
                  └── Envoy Gateway 自动分配 VIP 对外暴露服务
```

| 网络项 | 默认网段 / 地址 | 说明 |
| :--- | :--- | :--- |
| **KVM 私有网桥 (`k8sbr0`)** | `192.168.240.0/24`（网关 `.1`） | 避开常见家用/公司 WiFi 与 Docker 网段，切 WiFi 节点 IP 永不变化 |
| **LoadBalancer VIP 池** | `192.168.240.200 – 192.168.240.220` | 由 Cilium L2（或 Calico 下的 MetalLB）分配给 Envoy Gateway |
| **Pod CIDR / Service CIDR** | `10.244.0.0/16` / `10.96.0.0/16` | 集群内部网段，已自动写入 `NO_PROXY` |

---

## 4. 前置条件

| 检查项 | 要求 | 说明 |
| :--- | :--- | :--- |
| **系统环境** | Windows 10 / 11 + WSL2 | 推荐 Ubuntu 24.04 或 Debian 13，`/etc/wsl.conf` 需启用 `systemd=true` |
| **嵌套虚拟化** | WSL2 内存在 `/dev/kvm` | Win11 通常默认开启；如未开启，在 `%UserProfile%\.wslconfig` 添加 `nestedVirtualization=true` |
| **宿主机资源** | 内存 ≥ 16 GB，WSL2 所在宿主机物理盘剩余 ≥ 30 GB | KVM 懒分配内存（3 节点初期实占 ~3–5 GB），100G/150G 为精简置备 CoW 磁盘 |
| **WSL2 数据盘位置** | **强烈建议将 WSL2 迁移至非系统盘（如 `D:`）** | Windows 默认将 WSL2 虚拟盘 `ext4.vhdx` 放在 **`C:` 盘**，容易撑爆系统盘；`make doctor` / `make up` 会自动检测 `ext4.vhdx` 所在的真实 Windows 物理盘剩余空间，低于 `MIN_FREE_DISK_GB`（默认 30 GB）将**直接终止部署并提示** |
| **放置路径** | 位于 WSL2 原生 ext4 目录（如 `~/`） | **切勿**在 `/mnt/c` 或 `/mnt/d` 下直接运行 KVM（9p 挂载性能差且不支持 `0600` 密钥权限） |

> **如何将默认位于 C 盘的 WSL2 迁移到 D 盘（PowerShell 示例）**：
> ```powershell
> wsl --shutdown
> wsl --export Ubuntu-24.04 D:\wsl\ubuntu-24.04.tar
> wsl --unregister Ubuntu-24.04
> wsl --import Ubuntu-24.04 D:\wsl\Ubuntu-24.04 D:\wsl\ubuntu-24.04.tar --version 2
> ```

---

## 5. 快速开始（一键部署）

在 WSL2 终端中执行：

```bash
# 1. 克隆到 WSL2 本地目录
git clone <your-repo-url> ~/kubernetes
cd ~/kubernetes/wsl-kvm-k8s-lab

# 2. 生成本地配置（config.env 已被 .gitignore，不会提交到 GitHub）
make init-config
vim config.env    # 直连留空 UPSTREAM_PROXY=""；代理填 http://127.0.0.1:10800 或 socks5://...

# 3. 首次安装 WSL2 侧 KVM/libvirt 依赖（仅需执行一次）
sudo bash scripts/install-deps.sh "$USER"
# 首次加入 kvm/libvirt 组后，重新打开一个 WSL2 会话使组权限生效

# 4. 一键部署（二选一）
make up             # 3 节点集群（1 Master + 2 Worker）
make up-allinone    # 单节点 All-in-One（4C / 12G / 150G）

# 5. 一键全链路冒烟验收（节点 / 根分区 / 50 年证书 / PVC 读写 / Envoy Gateway VIP）
make verify            # 3 节点验收
make verify-allinone   # 单节点验收
```

---

## 6. 日常运维命令与 Helm 4

```bash
# 加载独立的 kubeconfig 与项目内置的 kubectl + Helm 4（不污染系统环境）
export KUBECONFIG=~/kubernetes/wsl-kvm-k8s-lab/.runtime/kubeconfig
export PATH=~/kubernetes/wsl-kvm-k8s-lab/.runtime/bin:$PATH

kubectl get nodes -o wide
kubectl top nodes
helm version    # 默认自动安装 Helm v4.x（缓存于 offline_pack/tools/helm）
```

> **Helm 3 / 4 双版本支持**：默认自动安装最新 **Helm 4**（`HELM_VERSION="4"`，缓存于 `offline_pack/tools/helm-v4`）；如需兼容旧 Chart 切换到 **Helm 3**，只需在 `config.env` 设置 `HELM_VERSION="3"`（或指定精确版本如 `"v3.17.3"`）。若希望全局直接运行 `helm`，可执行 `sudo ln -sf ~/kubernetes/wsl-kvm-k8s-lab/offline_pack/tools/helm-v4 /usr/local/bin/helm`。

| 分类 | 命令 | 说明 |
| :--- | :--- | :--- |
| **部署与体检** | `make doctor` | 只读体检（`/dev/kvm`、内存、依赖、代理连通性） |
| | `make up` / `make up-allinone` | 一键全量部署（支持幂等续跑与 `offline_pack/` 自动加速） |
| | `make addons` | 单独重跑/切换 CNI、Envoy Gateway、存储或监控组件 |
| | `make verify` / `make verify-allinone` | 5 项全链路冒烟验收 |
| **节点与快照** | `make status` | 查看 VM 状态、代理状态与 K8s 节点状态 |
| | `make ssh NODE=cp01` | 免密登录节点（支持 `cp01` / `wk01` / `wk02` / `allinone`） |
| | `make snapshot-save NAME=clean` | 为全部 VM 创建一致基线快照 |
| | `make snapshot-restore NAME=clean` | 10 秒原地回滚到干净快照 |
| **启停与销毁** | `make halt` / `make start` | 优雅关机释放内存 / 恢复启动 |
| | `make destroy` | 彻底销毁 VM、虚拟盘、快照、网桥与 `.runtime/`（**保留 `offline_pack/`**） |
| **离线加速包** | `make offline-export` | 导出当前集群容器镜像与工具至 `offline_pack/` |
| | `make offline-status` | 查看 `offline_pack/` 已缓存文件与体积 |

---

## 7. `offline_pack/` 离线加速包（销毁后快速重建）

`make destroy` **不会清理 `offline_pack/`**；仓库根 `.gitignore` 与 `offline_pack/.gitignore` 双重禁止大文件上传 GitHub。

| 子目录 | 存放内容 | 自动复用机制 |
| :--- | :--- | :--- |
| `offline_pack/images/` | `debian-13-genericcloud-amd64.qcow2` | 重建时零下载秒级 CoW 克隆 |
| `offline_pack/tools/` | `gost`、`kubectl`、`helm` (v4) | 控制端优先直接复用 |
| `offline_pack/containers/` | `cp-images.tar`、`worker-images.tar` | Ansible 自动 `ctr -n k8s.io images import` 预加载，重建提速 3–5 倍 |
| `offline_pack/packages/` | 可选离线 `.deb` / Helm Chart `.tgz` | 供扩展完全离线场景使用 |

---

## 8. WSL 内部 KVM 运维命令速查

### 进入 KVM 虚拟机的 3 种方式

| 方式 | 命令 | 适用场景与说明 |
| :--- | :--- | :--- |
| **Makefile 快捷登录（推荐）** | `make ssh NODE=cp01`（或 `wk01` / `wk02` / `allinone`） | 免密 SSH 登录 `debian` 用户（已配免密 `sudo`） |
| **原生 SSH 登录** | `ssh -i .runtime/ssh/id_ed25519 debian@192.168.240.11` | 配合自定义端口转发或脚本调用 |
| **串口控制台（应急排错）** | `virsh -c qemu:///system console k8s-cp-01`（按 `Ctrl + ]` 退出） | 查看内核/启动日志；默认无密码，如需登录可先 SSH 执行 `sudo passwd debian` |

### 常用 `virsh` / `qemu-img` 底层维护命令

| 运维场景 | 常用命令 |
| :--- | :--- |
| **查看 VM 列表与详情** | `virsh -c qemu:///system list --all`<br>`virsh -c qemu:///system dominfo k8s-cp-01` |
| **单机启停 / 强断电** | `virsh -c qemu:///system start\|shutdown\|reboot\|destroy k8s-cp-01` |
| **单机快照管理** | `virsh -c qemu:///system snapshot-create-as --domain k8s-cp-01 --name s1 --atomic`<br>`virsh -c qemu:///system snapshot-list k8s-cp-01`<br>`virsh -c qemu:///system snapshot-revert k8s-cp-01 s1` |
| **网络与 ARP 排查** | `virsh -c qemu:///system net-list --all`<br>`virsh -c qemu:///system net-dhcp-leases k8s-lab-net`<br>`ip neigh show dev k8sbr0` |
| **磁盘占用与 QEMU 日志** | `qemu-img info .runtime/vms/k8s-cp-01.qcow2`<br>`du -sh .runtime/vms/*.qcow2`<br>`sudo tail -n 50 /var/log/libvirt/qemu/k8s-cp-01.log` |
| **代理中转与 `libvirtd`** | `make proxy-stop && make proxy-start && tail -n 20 .runtime/gost.log`<br>`sudo systemctl restart libvirtd` |
| **彻底销毁并校验清空** | `make destroy`<br>`virsh -c qemu:///system list --all`（应为空） |

---

## 9. Windows 宿主机零污染直连（可选）

在 **Windows 管理员 PowerShell** 中添加临时内存路由（无 `-p`，重启自动清除，不改防火墙、不覆盖 `~/.kube/config`）：

```powershell
# 打通宿主机 -> 192.168.240.0/24（可直接 ping/ssh VM 及浏览器访问 Envoy Gateway VIP）
.\scripts\win-connect.ps1 -Distro Ubuntu-24.04

# 使用独立 kubeconfig
$env:KUBECONFIG="\\wsl.localhost\Ubuntu-24.04\home\<你的WSL用户名>\kubernetes\wsl-kvm-k8s-lab\.runtime\kubeconfig"
kubectl get nodes -o wide

# 不用时一键清除临时路由
.\scripts\win-disconnect.ps1
```

---

## 10. `config.env` 关键参数速查

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `CLUSTER_MODE` | `"multi"` | `"multi"`（3 节点）或 `"allinone"`（单节点 `4C/12G/150G`） |
| `K8S_VERSION` | `"latest"` | 自动解析最新稳定版，或固定 `"1.37"` / `"1.36"` / `"1.35"` |
| `HELM_VERSION` | `"4"` | 默认最新 **Helm 4**；可设为 `"3"`（最新 Helm 3）或精确版本如 `"v3.17.3"` / `"v4.3.3"` |
| `CERT_VALIDITY_DAYS` | `"18250"` | 50 年自定义私有证书有效期（同步设置 `cluster-signing-duration`） |
| `CNI_PLUGIN` | `"cilium"` | `"cilium"`（自带 L2 LB）或 `"calico"`（自动配 MetalLB L2） |
| `STORAGE_BACKEND` | `"local-path"` | `"local-path"`（极简 RWO）或 `"nfs"`（内置数据盘 NFS / 外部 NAS） |
| `EXTERNAL_NFS_SERVER` | `""` | 仅 `STORAGE_BACKEND="nfs"` 且对接外部 NAS 时填写 |
| `UPSTREAM_PROXY` | `""` | 留空直连；填写 `http://127.0.0.1:10800` 或 `socks5://...` 自动识别 WSL2 网关并启中转 |
| `VM_CPU_MODEL` | `"qemu64"` | 兼容 Intel / AMD 宿主机在 Hyper-V WSL2 嵌套 KVM 下稳定引导 |
| `MIN_FREE_DISK_GB` | `"30"` | 宿主机物理盘（WSL2 `ext4.vhdx` 所在盘）及 WSL2 ext4 最低剩余空间门槛，不足直接中止部署 |

---

## 11. 实测避坑与内置自动修复

| 问题现象 | 根因 | 本项目内置解法 |
| :--- | :--- | :--- |
| Debian 13 无头 VM 在 GRUB 处无限重启 | `virt-install --graphics none` 缺少虚拟显卡且 AMD 嵌套 KVM 不兼容 `host-passthrough` | 固化 `--machine pc` + `--cpu qemu64` + `--video vga`（零 GUI 开销，10 秒启动） |
| `etcd` / `apiserver` 定时重启 | Debian 13 自带 `containerd` 预置 `SystemdCgroup = false` | `containerd` 角色强制覆盖为 `SystemdCgroup = true` |
| Pod 卡在 `ContainerCreating`（找不到 `cilium-cni`） | Debian 13 `containerd` 默认 `bin_dir = "/usr/lib/cni"`，上游 CNI 装在 `/opt/cni/bin` | `containerd` 角色自动修正为 `bin_dir = "/opt/cni/bin"` |
| 预签发 PKI 下 Helm 报 RBAC `forbidden` | K8s v1.29+ `admin.conf` 默认组需额外绑定 | `k8s_pki` 角色为 `admin.conf` 签发 `/O=system:masters` |
| 中断重跑 `helm upgrade` 报 `pending-install` | Helm 4 移除了 `helm list -a` 短参数且残留 terminating 命名空间 | 自动 `helm list --pending` 清理并等待 `cilium-secrets` 命名空间释放 |
