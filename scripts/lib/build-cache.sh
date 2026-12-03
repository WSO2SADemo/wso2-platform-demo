#!/usr/bin/env bash
# build-cache.sh — "reuse images" for redeploys (source it).
#
# Every image build records a hash of its inputs in ~/.cache/wso2-demo-builds/<key>.hash. With
# REUSE_IMAGES=1 (deploy-usecase.sh / switch-usecase.sh --reuse-images) a build step is skipped when
#   - the inputs hash equals the recorded one, and
#   - the image is still in the local Docker daemon, and
#   - any extra path the caller needs (e.g. target/kubernetes of a bal build) still exists.
# Otherwise it builds as before. Inputs are the files the image is made from, so baked-in values (a UI's
# .env with IS client ids, the B2B landing's config.js) are part of the hash and force a rebuild when they
# change; runtime config (ConfigMaps, secrets, Config.toml) is excluded because it is applied separately.
#
#   bc_hash <dir> [<exclude-glob>...]          print the inputs hash of <dir>
#   bc_reuse <key> <image> <hash> [<path>...]  0 = reuse (REUSE_IMAGES=1 and everything matches)
#   bc_record <key> <hash>                     after a successful build
#   bc_bal_hash <dir>                          hash for a Ballerina package (sources + toml + bal version)

BC_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/wso2-demo-builds"

bc_hash() {
  local dir=$1; shift
  local prune=(-name target -o -name node_modules -o -name dist -o -name .git -o -name new_keys)
  local ex=() g; for g in "$@"; do ex+=(! -name "$g"); done
  ( cd "$dir" && find . \( "${prune[@]}" \) -prune -o -type f "${ex[@]}" -print | LC_ALL=C sort \
      | while IFS= read -r f; do printf '%s  ' "$f"; shasum -a 256 < "$f"; done ) | shasum -a 256 | cut -c1-16
}

bc_bal_hash() {
  local bal=/Library/Ballerina/bin/bal; [[ -x $bal ]] || bal=bal
  { bc_hash "$1" 'Config.toml*' 'config-map*' '*secret*.yaml' '*.md' '.DS_Store'; "$bal" version 2>/dev/null | head -1; } \
    | shasum -a 256 | cut -c1-16
}

bc_reuse() {
  local key=$1 image=$2 hash=$3 p; shift 3
  [[ "${REUSE_IMAGES:-0}" == 1 ]] || return 1
  [[ "$(cat "$BC_DIR/$key.hash" 2>/dev/null)" == "$hash" ]] || { echo "[INFO]  $key: inputs changed — rebuilding"; return 1; }
  docker image inspect "$image" >/dev/null 2>&1 || { echo "[INFO]  $key: image $image not in Docker — rebuilding"; return 1; }
  for p in "$@"; do [[ -e "$p" ]] || { echo "[INFO]  $key: $p missing — rebuilding"; return 1; }; done
  echo "[OK]    $key: inputs unchanged ($hash) — reusing image $image (REUSE_IMAGES=1)"
}

bc_record() { mkdir -p "$BC_DIR" && printf '%s\n' "$2" > "$BC_DIR/$1.hash"; }

# image name a Ballerina package's Cloud.toml builds (repository/name:tag)
bc_cloud_image() { awk -F'"' '/^repository/{r=$2} /^name/{n=$2} /^tag/{t=$2} END{print r"/"n":"t}' "$1/Cloud.toml"; }
