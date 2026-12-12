#!/usr/bin/env bash
# Usage: publish-fill.sh <project> <family> <version> <jar> [channel]
#   e.g. publish-fill.sh paper 1.20 1.20.6 'build/libs/paper-paperclip-*-mojmap.jar'
# Env:   FILL_API_URL, FILL_API_KEY, BUILD_NUMBER, BUILD_STARTED_AT (optional, ISO-8601 UTC)
# Needs: curl 7.76+, jq, git, openssl, md5sum, sha256sum
set -euo pipefail

if [ $# -lt 4 ]; then
  echo "usage: $0 <project> <family> <version> <jar> [channel]" >&2
  exit 1
fi
project=$1 family=$2 version=$3 channel=${5:-STABLE}
: "${FILL_API_URL:?}" "${FILL_API_KEY:?}" "${BUILD_NUMBER:?}"
api=${FILL_API_URL%/}
time=${BUILD_STARTED_AT:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}

shopt -s nullglob
files=($4)
if [ ${#files[@]} -ne 1 ]; then
  echo "expected exactly one file for '$4', found ${#files[@]}" >&2
  exit 1
fi
jar=${files[0]}

post() {
  local response
  if ! response=$(curl --fail-with-body -sS -X POST "$api$1" \
    -H "Authorization: $FILL_API_KEY" \
    -H "Content-Type: application/json" \
    -H "User-Agent: Fill (publish script)" \
    -d "$2"); then
    echo "$response" >&2
    return 1
  fi
  echo "$response"
}

id=$(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid)
name="$project-$version-$BUILD_NUMBER.jar"
md5=$(md5sum "$jar" | cut -d' ' -f1)
sha256=$(sha256sum "$jar" | cut -d' ' -f1)
download=$(jq -n --arg name "$name" --arg md5 "$md5" --arg sha256 "$sha256" --argjson size "$(wc -c < "$jar")" \
  '{name: $name, type: "application/java-archive", checksums: {md5: $md5, sha256: $sha256}, size: $size}')

# stage: get an upload url, then upload the jar to it
stage=$(post /v3/publishing/stage "$(jq -n --arg id "$id" --argjson download "$download" '{id: $id, download: $download}')")
curl --fail-with-body -sS --globoff -T "$jar" "$(jq -er .url <<< "$stage")" \
  -H "Content-MD5: $(openssl dgst -md5 -binary "$jar" | base64)" \
  -H "Content-Type: application/java-archive" \
  -H "x-amz-meta-sha256: $sha256"

# Just get the last commit message for simplicity
commit=$(jq -n \
  --arg sha "$(git rev-parse HEAD)" \
  --arg time "$(TZ=UTC git log -1 --date=format-local:%Y-%m-%dT%H:%M:%SZ --format=%ad)" \
  --arg message "$(git log -1 --format=%B)" \
  '{sha: $sha, time: $time, message: $message}')

post /v3/publishing/publish "$(jq -n \
  --arg id "$id" --arg project "$project" --arg family "$family" --arg version "$version" \
  --argjson build "$BUILD_NUMBER" --arg time "$time" --arg channel "$channel" \
  --argjson commit "$commit" --argjson download "$download" \
  '{id: $id, project: $project, family: $family, version: $version, build: $build, time: $time,
    channel: $channel, commits: [$commit], downloads: {"server:default": $download}}')" > /dev/null

echo "Published $name ($sha256)"
