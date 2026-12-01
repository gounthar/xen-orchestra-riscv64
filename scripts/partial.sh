#!/usr/bin/env bash
# Keep what a failed native job did build, so "Re-run failed jobs" only builds the rest.
# Node on riscv64 corrupts its heap now and then (see native-build.sh), and one unlucky
# workspace used to throw away every build that had succeeded around it.
#
#   partial.sh save <qemu-manifest> <built-list> <out-dir>   (from the XO checkout)
#   partial.sh restore <in-dir> <built-list>                  (from the XO checkout)
#
# save keeps a workspace from <built-list> only if its dist/ matches the QEMU manifest
# byte for byte, so a build that finished wrong is never carried forward. With it go all
# the other untracked files under the workspace (rest-api generates open-api/spec and
# src/open-api/routes, outside dist/), node_modules excluded. restore unpacks them and
# lists the workspaces in <built-list>, which build-deps.mjs and native-build.sh skip.
# The full manifest comparison at the end of native-build.sh still runs on the result.
set -euo pipefail

save() {
  local ref list out name loc want have
  ref=$(realpath "$1")
  list=$2
  out=$(realpath -m "$3")
  mkdir -p "$out"
  if [ ! -s "$list" ]; then
    echo "partial: nothing was built, nothing to keep"
    return 0
  fi
  # Enumerate first: a failure here must stop the save (set -e), not leave an empty
  # artifact that replaces a good one from an earlier attempt.
  local pairs
  pairs=$(node -e '
    const { execFileSync } = require("node:child_process")
    const raw = execFileSync("yarn", ["--silent", "workspaces", "info", "--json"], { encoding: "utf8" })
    const info = JSON.parse(raw.slice(raw.indexOf("{")))
    const names = require("node:fs").readFileSync(process.argv[1], "utf8").split("\n").filter(Boolean)
    for (const n of new Set(names)) if (info[n]) console.log(n + "\t" + info[n].location)
  ' "$(realpath "$list")")
  : >"$out/built-workspaces"
  : >"$out/files"
  while IFS=$'\t' read -r name loc; do
    want=$(grep -F "  ./$loc/dist/" "$ref" | sort -u || true)
    have=$(if [ -d "$loc/dist" ]; then
      find "./$loc/dist" -type f -print0 | sort -z | xargs -0 -r sha256sum | sort -u
    fi)
    if [ -n "$want" ] && [ "$want" = "$have" ]; then
      echo "partial: keep $name"
      echo "$name" >>"$out/built-workspaces"
      git ls-files -o -z -- "$loc" ':(exclude)**/node_modules/**' >>"$out/files"
    else
      echo "partial: drop $name (dist/ does not match the QEMU build)"
    fi
  done <<<"$pairs"
  if [ ! -s "$out/built-workspaces" ]; then
    # Nothing worth keeping: leave no files, so the upload is skipped and an earlier
    # attempt's artifact stays.
    rm -f "$out/built-workspaces" "$out/files"
    echo "partial: nothing matched, nothing to keep"
    return 0
  fi
  tar --null -T "$out/files" -czf "$out/outputs.tar.gz"
  rm "$out/files"
  echo "partial: kept $(wc -l <"$out/built-workspaces") workspace(s), $(du -h "$out/outputs.tar.gz" | cut -f1)"
}

restore() {
  local in=$1 list=$2
  if [ ! -s "$in/built-workspaces" ]; then
    echo "partial: no build kept from an earlier attempt"
    return 0
  fi
  tar -xzf "$in/outputs.tar.gz"
  cat "$in/built-workspaces" >>"$list"
  echo "partial: restored $(wc -l <"$in/built-workspaces") workspace(s) from an earlier attempt:"
  sed 's/^/  /' "$in/built-workspaces"
}

case ${1:-} in
save)
  shift
  save "$@"
  ;;
restore)
  shift
  restore "$@"
  ;;
*)
  echo "usage: $0 save <qemu-manifest> <built-list> <out-dir> | restore <in-dir> <built-list>" >&2
  exit 2
  ;;
esac
