#!/usr/bin/env bash
# Copies one GitHub release to Codeberg so the in-app updater has a backup.
# Idempotent: re-running reuses the release and skips assets already there.
#
# env: CB_API (e.g. https://codeberg.org/api/v1/repos/OWNER/REPO), CB_TOKEN,
#      TAG, NAME, BODY_FILE, PRERELEASE (true/false), ASSET_DIR
set -euo pipefail

auth=(-H "Authorization: token ${CB_TOKEN}")

# Reuse the release if this tag already exists there, else create it.
code=$(curl -s -o rel.json -w '%{http_code}' "${auth[@]}" "${CB_API}/releases/tags/${TAG}")
if [ "$code" != "200" ]; then
  jq -n --arg tag "$TAG" --arg name "$NAME" --rawfile body "$BODY_FILE" \
        --argjson pre "${PRERELEASE:-false}" \
    '{tag_name:$tag, name:$name, body:$body, prerelease:$pre, draft:false, target_commitish:"main"}' \
    > payload.json
  curl -fsS "${auth[@]}" -H 'Content-Type: application/json' \
    -d @payload.json -o rel.json "${CB_API}/releases"
fi
id=$(jq -r .id rel.json)

shopt -s nullglob
files=("${ASSET_DIR}"/*)
[ ${#files[@]} -gt 0 ] || { echo "no assets in ${ASSET_DIR}" >&2; exit 1; }

for f in "${files[@]}"; do
  [ -f "$f" ] || continue
  n=$(basename "$f")
  if jq -e --arg n "$n" '.assets[]? | select(.name==$n)' rel.json >/dev/null; then
    echo "skip $n (already on Codeberg)"; continue
  fi
  echo "upload $n"
  curl -fsS "${auth[@]}" -F "attachment=@${f}" \
    "${CB_API}/releases/${id}/assets?name=${n}" -o /dev/null
done
