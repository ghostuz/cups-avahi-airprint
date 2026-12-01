#!/bin/bash
# 构建 hplj1018 派生镜像并推送到阿里云 ACR(个人版)。
# 用法:hplj1018/release-acr.sh [TAG] [BASE_IMAGE]
#   TAG        默认 hplj1018
#   BASE_IMAGE 默认 ghcr.io/pocho-labs/cups-avahi-airprint:latest
#
# 关键坑(实测,与 clashsub 项目同源):阿里云个人版 ACR 不认识 OCI media
# type,必须 --output type=image,push=true,oci-mediatypes=false 且
# --provenance=false,否则 manifest 被拒收(unknown manifest class)。
#
# 凭据:复用 docker 里已缓存的 ACR 登录(先探测,失败才交互式登录)。

set -euo pipefail

TAG="${1:-hplj1018}"
BASE_IMAGE="${2:-ghcr.io/pocho-labs/cups-avahi-airprint:latest}"

ACR_REGISTRY="${ACR_REGISTRY:-crpi-ru8ikm2h37qovpu5.cn-chengdu.personal.cr.aliyuncs.com}"
ACR_NAMESPACE="${ACR_NAMESPACE:-d2xstudio}"
IMAGE="$ACR_REGISTRY/$ACR_NAMESPACE/cups-avahi-airprint:$TAG"
REGISTRY_HOST="${ACR_REGISTRY%%/*}"

ROOT=$(cd "$(dirname "$0")/.." && pwd)

echo "目标: ${IMAGE}(基础镜像 ${BASE_IMAGE})"

# ---- 登录(已有凭据则跳过)----
if ! docker manifest inspect "$IMAGE" >/dev/null 2>&1; then
    if ! docker manifest inspect "$ACR_REGISTRY/$ACR_NAMESPACE/clashsub:latest" >/dev/null 2>&1; then
        echo "ACR 无缓存凭据,登录 ${REGISTRY_HOST}"
        read -rp "ACR 用户名: " ACR_USERNAME
        read -rsp "ACR 密码: " PASS && echo
        for _ in 1 2 3 4 5; do
            printf '%s' "$PASS" | docker login --username "$ACR_USERNAME" --password-stdin "$REGISTRY_HOST" && break
            sleep 2
        done
        unset PASS
    fi
fi
# 再探测一次,确认可拉可推
if ! docker manifest inspect "$ACR_REGISTRY/$ACR_NAMESPACE/clashsub:latest" >/dev/null 2>&1; then
    echo "ACR 访问仍失败" >&2
    exit 1
fi

# ---- 构建 + 推送(linux/amd64:绿联 NAS 是 x86)----
cd "$ROOT"
for attempt in 1 2 3; do
    if docker buildx build --provenance=false \
        --output type=image,push=true,oci-mediatypes=false \
        --platform linux/amd64 \
        --build-arg BASE_IMAGE="$BASE_IMAGE" \
        -t "$IMAGE" \
        -f hplj1018/Dockerfile .; then
        echo "完成 —— ${IMAGE} 已推送"
        exit 0
    fi
    echo "第 ${attempt} 次推送失败,5 秒后重试" >&2
    sleep 5
done
echo "推送仍失败" >&2
exit 1
