#!/usr/bin/env bash
# Make every `node` started from a Node directory run with --no-parallel-scavenge.
#
# V8's parallel scavenger (the young-generation GC) crashes on SpacemiT K1 boards. Same board
# (BPI-F3), alternating runs with and without the flag: xo-web's gulp build crashed 5/5
# without it and 0/5 with it, a vite build failed 10/12 and 0/12 (nodejs/node#66845). On the
# RISE runner (run 52791610464), tsc on xo-server-openmetrics failed 11/12 and 0/12, on
# rest-api 3/12 and 0/12. It avoids the crash; it is not a proven fix, so the retries and
# the QEMU comparison stay.
#
# NODE_OPTIONS refuses the flag, so bin/node becomes a wrapper around bin/node-real. Both must
# stay in the same directory: yarn 1 prepends dirname(process.execPath) to PATH, and would
# otherwise put the unwrapped binary first. Yarn 1 also puts a `node` script of its own at the
# front of PATH, which runs process.execPath, so without the preload below everything started by
# `yarn run` loses the flag (run 52803835234: tsc failed 9/9). The preload makes
# process.execPath name the wrapper. native-build.sh checks the flag through yarn.
# Usage: wrap-node.sh <node-dir>
set -euo pipefail
bin=$(realpath "$1")/bin
flag=--no-parallel-scavenge
"$bin/node" "$flag" -e 0 || { echo "wrap-node: this Node does not accept $flag" >&2; exit 1; }
[ -e "$bin/node-real" ] || mv "$bin/node" "$bin/node-real"
echo "process.execPath = '$bin/node'" > "$bin/node-execpath.cjs"
cat > "$bin/node" <<WRAP
#!/bin/sh
exec "$bin/node-real" $flag --require "$bin/node-execpath.cjs" "\$@"
WRAP
chmod +x "$bin/node"
[ "$("$bin/node" -p 'process.execArgv[0]')" = "$flag" ] || { echo "wrap-node: the wrapper does not pass $flag" >&2; exit 1; }
[ "$("$bin/node" -p 'process.execPath')" = "$bin/node" ] || { echo "wrap-node: process.execPath is not the wrapper" >&2; exit 1; }
echo "node in $bin runs with $flag"
