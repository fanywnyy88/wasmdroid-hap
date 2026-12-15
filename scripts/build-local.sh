#!/usr/bin/env bash
# 本机已有 DevEco Studio / hvigorw 时使用。
#   bash scripts/build-local.sh            # 下载 wasmdroid v0.0.1 资源 + 编译
#   bash scripts/build-local.sh --no-assets# 不下载资源，用现有 rawfile 编译
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
ASSETS=1
[ "${1:-}" = "--no-assets" ] && ASSETS=0

setup_node_java() {
  if [ -n "${DEVECO_SDK_HOME:-}" ]; then return; fi
  for d in /Applications/DevEco-Studio.app/Contents /opt/deveco /usr/local/deveco "${HOME}/DevEcoStudio"; do
    if [ -d "$d" ]; then
      export DEVECO_SDK_HOME="$d/sdk"
      export JAVA_HOME="$d/jbr"
      export PATH="$d/tools/node/bin:$d/tools/hvigor/bin:$PATH"
      return
    fi
  done
}
setup_node_java
command -v hvigorw >/dev/null || { echo "找不到 hvigorw：请安装 DevEco Studio 或在已配置 DEVECO_SDK_HOME 的终端里运行"; exit 1; }

BASE="https://github.com/Aditya1404Sal/wasmdroid/releases/download/v0.0.1"
if [ "$ASSETS" = "1" ]; then
  mkdir -p staging
  for f in wasmdroid-page.zip android-25b3694716302df8.erofs set-1080-4cpus-home.kwsnap.gz set-1080-4cpus-data.kwsparse.gz set-1080-8cpus-home.kwsnap.gz set-1080-8cpus-data.kwsparse.gz; do
    [ -s "staging/$f" ] || curl -fL --retry 6 -C - -o "staging/$f" "$BASE/$f"
  done
  rm -rf entry/src/main/resources/rawfile/web
  mkdir -p entry/src/main/resources/rawfile/web entry/src/main/resources/rawfile/files
  unzip -q staging/wasmdroid-page.zip -d entry/src/main/resources/rawfile/web
  rm -rf entry/src/main/resources/rawfile/web/lineage/v6/1440
  cp staging/android-25b3694716302df8.erofs entry/src/main/resources/rawfile/files/
  cp staging/set-1080-4cpus-home.kwsnap.gz entry/src/main/resources/rawfile/files/
  cp staging/set-1080-4cpus-data.kwsparse.gz entry/src/main/resources/rawfile/files/
  cp staging/set-1080-8cpus-home.kwsnap.gz entry/src/main/resources/rawfile/files/
  cp staging/set-1080-8cpus-data.kwsparse.gz entry/src/main/resources/rawfile/files/
fi

hvigorw clean --no-daemon || true
hvigorw assembleHap --mode module -p product=default -p buildMode=release --no-daemon
find "$ROOT/entry/build" -name '*.hap' -type f -print
