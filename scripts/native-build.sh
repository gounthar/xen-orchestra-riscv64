#!/usr/bin/env bash
# On a native riscv64 runner (RISE ubuntu-24.04-riscv), from the XO checkout: install, build
# xo-server, xo-lib (the one workspace dependency of xo-web, which only builds under QEMU) and
# XO 6 (vite only: its vue-tsc type-check runs in the QEMU build and emits no
# files), then require the outputs to match the QEMU build byte for byte. Node on riscv64 has
# a heap-corruption bug on real hardware, so a native build that finishes is not trusted on
# its own. Failed builds are retried under --predictable --max-opt=0 (see below).
# Usage: native-build.sh <bindings-dir> <logs-dir> <qemu-manifest>
set -euo pipefail
bindings=$(realpath "$1"); logs=$(realpath -m "$2"); ref=$(realpath "$3"); mkdir -p "$logs"
ci=$(dirname "$(realpath "$0")")
# Retry wrapper as a copy of the Node directory: yarn 1 prepends dirname(execPath)
# to PATH, so a lone `node` shim elsewhere on PATH is bypassed; here execPath's own dir holds it.
real=$(dirname "$(dirname "$(command -v node)")")
pred=$RUNNER_TEMP/node-predictable
cp -a "$real" "$pred"; mv "$pred/bin/node" "$pred/bin/node-real"
# --max-opt=0 caps V8 at its lowest tier. On the RISE runner (run 46627656508, tsc on
# @vates/iscsi, Node 22.23.3) it crashed 0/6 against 2/6 with no flag and 3/6 with
# --no-maglev, at about 2.3x the tsc time; --predictable alone failed 4/4 retries per job
# in run 46582933510. It only slows the retries, never the first attempt.
printf '#!/bin/sh\nexec "$(dirname "$0")/node-real" --predictable --max-opt=0 "$@"\n' > "$pred/bin/node"
chmod +x "$pred/bin/node"
export PREDICTABLE_SHIM=$pred/bin BUILT_LIST=$logs/built-workspaces RETRIES=3
install() { CXXFLAGS=-DLEVELDB_ATOMIC_PRESENT /usr/bin/time -v yarn 2>&1 | tee -a "$logs/install.log" | tail -3; }
# yarn itself has hit the heap corruption (run 36277817399: "Cannot create property 'onDone'
# on number '48'"), so a failed install is retried once under --predictable.
install || { echo "install failed, retrying under --predictable"; PATH="$pred/bin:$PATH" install; }
"$ci/install-bindings.sh" . "$bindings" | tee "$logs/bindings.log"
"$ci/patch-node-modules.sh" | tee -a "$logs/bindings.log"
/usr/bin/time -v node "$ci/build-deps.mjs" xo-server @vates/fuse-vhd xo-lib $("$ci/plugins.sh") 2>&1 | tee "$logs/server.log" | grep '^BUILD\|Elapsed'
xo6() { ( cd @xen-orchestra/web && /usr/bin/time -v yarn run build-only ) 2>&1 | tee -a "$logs/xo6.log" | tail -3; }
xo6 || { for i in 1 2 3; do echo "XO 6 build failed, retry $i under --predictable"; PATH="$pred/bin:$PATH" xo6 && break; [ "$i" = 3 ] && exit 1; done; }
"$ci/manifest.sh" > "$logs/native.sha256"
if cmp -s "$ref" "$logs/native.sha256"; then
  echo "native build matches the QEMU build: $(wc -l < "$ref") files"
else
  diff "$ref" "$logs/native.sha256" > "$logs/manifest.diff" || true
  echo "native build DIFFERS from the QEMU build ($(grep -c '^<' "$logs/manifest.diff") lines):"
  head -20 "$logs/manifest.diff"; exit 1
fi
