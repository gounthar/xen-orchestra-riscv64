#!/usr/bin/env bash
# Install riscv64 Node from unofficial-builds (sha256-checked) into NODE_DIR (default /opt/node).
# Used in the QEMU container, and on the self-hosted native runner (setup-node appends /dist to
# its mirror URL, which unofficial-builds does not serve).
set -euo pipefail
v=${NODE_VERSION:-v22.23.2}; base=https://unofficial-builds.nodejs.org/download/release/$v
t=node-$v-linux-riscv64.tar.xz
curl -fsSLO "$base/$t"; curl -fsSL "$base/SHASUMS256.txt" | grep " $t\$" | sha256sum -c -
d=${NODE_DIR:-/opt/node}
mkdir -p "$d" && tar -xJf "$t" -C "$d" --strip-components=1 && rm "$t"
