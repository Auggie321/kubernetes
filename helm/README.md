# Helm 指南（v3 / v4 及版本演进对比）

> Helm 4 已于 2025 年底（Helm 10 周年）正式发布，是自 Helm 3 以来时隔 6 年的首个大版本更新。它**向后兼容现有 Helm 3（Chart API v2）的 Chart**，并在底层全面引入了 Kubernetes **Server-Side Apply（SSA）**、`kstatus` 状态追踪与 **WebAssembly（Wasm）插件体系**。

## 一、Helm v2 / v3 / v4 核心对比

| 对比维度 | Helm v2（已淘汰） | Helm v3（长期主流） | Helm v4（新一代） |
| :--- | :--- | :--- | :--- |
| **整体架构** | C/S 架构（客户端 + 集群内 **Tiller** 服务端） | 纯客户端架构（移除 Tiller，直连 kube-apiserver） | 纯客户端架构（内核与 Go SDK 模块化重构） |
| **权限模型** | 依赖 Tiller 的 ServiceAccount（常被赋予过高权限） | 直接复用本地 `kubeconfig` / RBAC 权限 | 直接复用本地 `kubeconfig` / RBAC 权限 |
| **资源变更方式** | 两路合并（2-way Strategic Merge Patch） | 客户端三路合并（3-way Strategic Merge Patch） | 原生 **Server-Side Apply（SSA）**（新 Release 默认启用） |
| **就绪等待（`--wait`）** | 简单内置轮询逻辑 | 自定义内置轮询逻辑 | 集成 **`kstatus`** 标准化健康/就绪状态追踪 |
| **插件机制** | 原生二进制/脚本插件 | 原生二进制/脚本插件 | 支持 **WebAssembly（Wasm）沙箱插件** + 传统 CLI 插件 |
| **Post-Renderer** | 不支持 | `--post-renderer` 可直接传可执行文件路径 | 必须以 **Helm 插件**形式注册使用（破坏性变更） |
| **OCI 仓库支持** | 不支持 | 支持（3.8+ GA），支持按 tag 拉取/安装 | 增强：支持 **OCI Digest 锁定**（`@sha256:...`），`registry login` 仅接受域名 |
| **Values 配置** | 单文档 YAML | 单文档 YAML | 原生支持**多文档 YAML（Multi-Document Values）** |
| **Release 命名** | 全局唯一，默认自动生成随机名（`--name` 可选） | 命名空间内唯一，必须显式指定名称或加 `--generate-name` | 同 v3，并增强卸载归属校验与回滚 `--description` 记录 |
| **Chart 兼容性** | `apiVersion: v1` | 兼容 `v1`，默认 `apiVersion: v2` | 完整兼容 `v2` Chart，为后续 `Chart v3` 铺路 |

## 二、Helm v4 核心新特性与升级注意事项

1. **默认启用 Server-Side Apply（SSA）**
   - Helm 3 的客户端三路合并容易与 Operator / HPA / Webhook 产生字段冲突或残留陈旧字段；Helm 4 将字段归属与冲突管理交给 Kubernetes API Server。
   - **平滑兼容（Latching 机制）**：新安装的 Release 默认使用 SSA；而对既有 Helm 3 Release 执行 `upgrade` / `rollback` 时，会沿用它原来的客户端 Apply 模式，除非显式传 `--server-side` 切换。
2. **基于 `kstatus` 的就绪状态追踪**
   - `--wait` 底层改用 Kubernetes 生态标准的 `kstatus` 库（与 Flux 等 GitOps 工具一致），对 Deployment、Job、CRD 等复杂资源的就绪和删除判断更准确。
3. **WebAssembly（Wasm）沙箱插件（HIP-0026）**
   - 除传统本地二进制插件外，支持基于 Wasm 的跨平台沙箱插件，覆盖 CLI 插件、Getter 插件、Post-Renderer 插件以及自定义模板函数扩展，安全性显著提升。
4. **更严格的供应链与 OCI 能力**
   - 支持直接通过不可变摘要安装 OCI Chart：`helm install myapp oci://registry.example.com/charts/app@sha256:<digest>`。
   - **破坏性变更**：`helm registry login` 不再接受完整 URL 路径，只能传入域名（如 `helm registry login registry.example.com`）。
5. **Post-Renderer 插件化（破坏性变更）**
   - CI/CD 中若曾使用 `--post-renderer ./my-script.sh`，升级 Helm 4 后需将其封装为正式 Helm 插件再引用插件名。

## 三、核心概念

- **Chart**：Kubernetes 应用打包格式（包含模板、默认 `values.yaml` 与元信息）
- **Repository / OCI Registry**：存放 Chart 包的仓库（支持传统 HTTP Repo 和 OCI 镜像仓库）
- **Release**：Chart 在集群中的一次具体部署实例（`Chart + Values -> Release`）

Chart 搜索推荐官网：[Artifact Hub](https://artifacthub.io/)

## 四、安装 Helm（Linux / WSL）

```bash
# 安装最新 Helm v4（推荐新环境使用）
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4 | bash

# 如需兼容旧流水线，也可安装 Helm v3
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# 验证版本
helm version
```

Windows 宿主机也可通过包管理器安装：`winget install Helm.Helm` 或 `scoop install helm`。

## 五、仓库与 OCI 管理

```bash
# 传统 HTTP Chart 仓库
helm repo add bitnami https://charts.bitnami.com/bitnami
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts

helm repo update
helm repo list
helm search repo nginx

# OCI 仓库登录（注意：Helm v4 仅接受域名，不要带 https:// 或子路径）
helm registry login registry.example.com

# Helm v4：通过不可变 OCI Digest 安装（防供应链篡改）
helm install my-app oci://registry.example.com/charts/app@sha256:<digest> \
  -n demo --create-namespace
```

## 六、Release 生命周期管理（v3 / v4 通用及 v4 增强）

```bash
# 安装或升级（幂等操作，最常用）
helm upgrade --install my-nginx bitnami/nginx \
  -n demo --create-namespace \
  -f values.yaml

# Helm v4：显式指定开启/关闭 Server-Side Apply（升级旧 Release 迁移到 SSA 时有用）
helm upgrade --install my-nginx bitnami/nginx \
  -n demo -f values.yaml --server-side

# 仅本地渲染模板，不实际下发（排查利器）
helm template my-nginx bitnami/nginx -f values.yaml

# 查看集群中的 Release、生效配置与历史版本
helm list -A
helm status my-nginx -n demo
helm get values my-nginx -n demo
helm history my-nginx -n demo

# 回滚到指定版本（Helm v4 支持 --description 记录回滚原因）
helm rollback my-nginx 1 -n demo --description "rollback due to config issue"

# 卸载 Release
helm uninstall my-nginx -n demo
```

## 七、Chart 调试与打包

```bash
# 拉取并解压 Chart 查看默认 values.yaml
helm pull ingress-nginx/ingress-nginx --untar

# 查看 Chart 默认配置（不下载）
helm show values ingress-nginx/ingress-nginx > values.yaml

# 自建与校验 Chart
helm create mychart
helm lint ./mychart
helm package ./mychart
```

## 八、老用户迁移速记（v2 -> v3 -> v4）

- **从 v2 过来**：彻底忘记 `helm init`、`Tiller` 和 `stable/` 仓库；`helm delete` 改为 `helm uninstall`，`helm inspect` 改为 `helm show`，安装时 Release 名称必传（或加 `--generate-name`）。
- **从 v3 升级到 v4**：日常 90% 的命令（`upgrade --install`、`template`、`list`、`uninstall`、`pull`）完全不变；重点留意三处差异即可：
  1. 新 Release 默认走 **Server-Side Apply**；
  2. `helm registry login` 只填**域名**；
  3. `--post-renderer` 必须改用**插件**而非直接传脚本路径。
