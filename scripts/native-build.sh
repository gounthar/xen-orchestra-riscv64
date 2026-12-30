#!/usr/bin/env bash
# On a native riscv64 runner (RISE ubuntu-24.04-riscv), from the XO checkout: install, build
# xo-server, xo-lib, xo-web (XO 5) if NATIVE_XO5=true, and XO 6 (vite only: its vue-tsc
# type-check runs in the QEMU build and emits no files), then require the outputs to match the
# QEMU build byte for byte. Without NATIVE_XO5, the caller puts the QEMU build of xo-web in
# packages/xo-web/dist first. Node on riscv64 has
# a heap-corruption bug on real hardware, so a native build that finishes is not trusted on
# its own. Failed builds are simply retried (see below), and partial.sh keeps what a failed
# job did build for the next attempt.
# Usage: native-build.sh <bindings-dir> <logs-dir> <qemu-manifest> [<partial-dir>]
set -euo pipefail
bindings=$(realpath "$1"); logs=$(realpath -m "$2"); ref=$(realpath "$3"); partial=${4:-}; mkdir -p "$logs"
ci=$(dirname "$(realpath "$0")")
# node is a wrapper that adds --no-parallel-scavenge (wrap-node.sh), which stopped the
# crashes in tests on the BPI-F3 and on the RISE runner. A failed build is still retried, up
# to RETRIES times: the flag is not a proven fix. Other flags did not help on the
# RISE runner: --predictable alone failed 4/4 retries per job (run 46582933510), and with
# --max-opt=0 added 8 of 10 retries still crashed (run 46657528987). Other Node lines were
# no better (run 46684535201: tsc on rest-api failed 2/5 on 22.23.3, 4/5 on 20.20.2, and
# 24.22.3 and 26.0.0 segfaulted every time). A crash is luck, and the QEMU comparison
# below catches a build that finished wrong, so retrying is safe.
export BUILT_LIST=$logs/built-workspaces RETRIES=8
# Check it the way the builds start node: through a yarn script (see wrap-node.sh).
probe=$(mktemp -d)
echo '{"name":"probe","version":"1.0.0","license":"MIT","scripts":{"flags":"node -p process.execArgv[0]"}}' > "$probe/package.json"
# Yarn can crash here like anywhere else, so an empty answer is asked again.
flags=''
for _ in 1 2 3; do
  flags=$(yarn --silent --cwd "$probe" run flags) || flags=''
  [ -z "$flags" ] || break
done
rm -r "$probe"
[ "$flags" = --no-parallel-scavenge ] || { echo "node started by yarn runs without --no-parallel-scavenge (got: $flags)"; exit 1; }
echo "node started by yarn runs with $flags"
install() { CXXFLAGS=-DLEVELDB_ATOMIC_PRESENT /usr/bin/time -v yarn 2>&1 | tee -a "$logs/install.log" | tail -3; }
# yarn itself has hit the heap corruption (run 36277817399: "Cannot create property 'onDone'
# on number '48'"), so a failed install is retried.
install || install || { echo "install failed twice, last try"; install; }
"$ci/install-bindings.sh" . "$bindings" | tee "$logs/bindings.log"
"$ci/patch-node-modules.sh" | tee -a "$logs/bindings.log"
# Workspaces kept by an earlier attempt of this job (partial.sh save) are restored and skipped.
[ -z "$partial" ] || "$ci/partial.sh" restore "$partial" "$BUILT_LIST"
# A failed dependency no longer stops the job before XO 6: whatever builds is kept for the
# next attempt, so each attempt gets as far as it can.
deps=0
xo5=(); [ "${NATIVE_XO5:-false}" != true ] || xo5=(xo-web)
/usr/bin/time -v node "$ci/build-deps.mjs" xo-server @vates/fuse-vhd xo-lib "${xo5[@]}" $("$ci/plugins.sh") 2>&1 | tee "$logs/server.log" | grep '^BUILD\|Elapsed' || deps=$?
xo6() { ( cd @xen-orchestra/web && /usr/bin/time -v yarn run build-only ) 2>&1 | tee -a "$logs/xo6.log" | tail -3; }
if grep -qx '@xen-orchestra/web' "$BUILT_LIST" 2>/dev/null; then
  echo "XO 6 kept from an earlier attempt"
else
  xo6 || { for i in $(seq "$RETRIES"); do echo "XO 6 build failed, retry $i"; xo6 && break; [ "$i" = "$RETRIES" ] && exit 1; done; }
  echo '@xen-orchestra/web' >> "$BUILT_LIST"
fi
if [ "$deps" != 0 ]; then echo "xo-server or a dependency failed to build, see server.log"; exit 1; fi
"$ci/manifest.sh" > "$logs/native.sha256"
if cmp -s "$ref" "$logs/native.sha256"; then
  echo "native build matches the QEMU build: $(wc -l < "$ref") files"
else
  diff "$ref" "$logs/native.sha256" > "$logs/manifest.diff" || true
  echo "native build DIFFERS from the QEMU build ($(grep -c '^<' "$logs/manifest.diff") lines):"
  head -20 "$logs/manifest.diff"; exit 1
fi
