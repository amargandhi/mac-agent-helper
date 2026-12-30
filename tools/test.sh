#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
base=$PWD/.scratch/packaging
export CLANG_MODULE_CACHE_PATH=$base/clang TMPDIR=$base/tmp
mkdir -p "$base"/{clang,tmp,cache,conf,sec}
for script in tools/*.sh packaging/*.sh packaging/tests/*.sh; do
    /bin/zsh -n "$script"
done
plutil -lint packaging/Info.plist
packaging/tests/check.sh
if [[ ${1:-} == --packaging-only ]]; then exit 0; fi
AGENTHELPER_HOME=$(mktemp -d "$TMPDIR/home.XXXXXXXX")
export AGENTHELPER_HOME
trap 'rm -rf "$AGENTHELPER_HOME"' EXIT
swift test --disable-sandbox -j 4 --scratch-path "${SCRATCH_PATH:-$base/out}" --cache-path "$base/cache" \
    --config-path "$base/conf" --security-path "$base/sec" "$@"
