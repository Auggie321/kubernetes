# Helm v3 常用指南

> Helm v3 已彻底移除 v2 时代的服务器端组件 **Tiller**，直接通过本地 `kubeconfig` 与 Kubernetes API Server 交互，安全性和运维体验大幅提升。

## 一、核心概念

- **Chart**：Kubernetes 应用打包格式（包含模板、默认 `values.yaml` 与元信息）
- **Repository / OCI Registry**：存放 Chart 包的仓库（支持传统 HTTP Repo 和 OCI 镜像仓库）
- **Release**：Chart 在集群中的一次具体部署实例（`Chart + Values -> Release`）

Chart 搜索推荐官网：[Artifact Hub](https://artifacthub.io/)

## 二、安装 Helm v3（Linux / WSL）

```bash
# 官方脚本安装
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# 验证版本
helm version
```

## 三、仓库管理

```bash
# 添加常用仓库
helm repo add bitnami https://charts.bitnami.com/bitnami
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts

# 更新仓库索引 / 查看已添加仓库
helm repo update
helm repo list

# 搜索 Chart
helm search repo nginx
helm search hub wordpress
```

## 四、Release 生命周期管理

```bash
# 安装或升级（最常用，幂等操作）
helm upgrade --install my-nginx bitnami/nginx \
  -n demo --create-namespace \
  -f values.yaml

# 仅渲染模板，不实际下发（排查利器）
helm template my-nginx bitnami/nginx -f values.yaml

# 查看集群中的 Release
helm list -A
helm status my-nginx -n demo

# 查看某 Release 当前生效的配置与历史版本
helm get values my-nginx -n demo
helm history my-nginx -n demo

# 回滚到指定版本
helm rollback my-nginx 1 -n demo

# 卸载 Release
helm uninstall my-nginx -n demo
```

## 五、Chart 调试与打包

```bash
# 拉取并解压 Chart 查看默认 values.yaml
helm pull ingress-nginx/ingress-nginx --untar

# 查看 Chart 默认配置（不下载）
helm show values ingress-nginx/ingress-nginx > values.yaml

# 自建 Chart
helm create mychart
helm lint ./mychart
helm package ./mychart
```
