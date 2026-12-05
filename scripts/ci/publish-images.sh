#!/bin/sh
# Publish the release and engine images (feature 049, contracts/workflows.md).
#
#   publish-images.sh <edge|version> <commit_tag> [<version>]
#
# Expects the locally loaded images autonomous-release:ci and autonomous-engine:ci
# (docker-bake.hcl). Wave 1 pushes the immutable tags of both images (version tag,
# commit tag); wave 2 pushes the moving tag (edge | latest) of both images, only
# when wave 1 had no failure or refusal. An immutable tag that already exists is
# never overwritten:
#   version tag present                       -> refused (stop)
#   commit tag present, same revision label   -> kept
#   commit tag present, other revision label  -> failed (stop)
#   lookup error other than "not found"       -> failed (stop; never assume absent)
# Exit 0 only when every row is published or kept.
#
# Env: AUTONOMOUS_REGISTRY (default ghcr.io/rzcastilho), REVISION or GITHUB_SHA
# (full commit SHA expected in the revision label), GITHUB_STEP_SUMMARY (optional).
set -u

REGISTRY="${AUTONOMOUS_REGISTRY:-ghcr.io/rzcastilho}"
REVISION="${REVISION:-${GITHUB_SHA:-}}"
IMAGES="autonomous-release autonomous-engine"

usage() {
  echo "usage: $0 <edge|version> <commit_tag> [<version>]" >&2
  exit 2
}

[ $# -ge 2 ] || usage
kind="$1"
commit_tag="$2"
version="${3:-}"

case "$kind" in
  edge)
    moving="edge"
    immutable="$commit_tag"
    ;;
  version)
    [ -n "$version" ] || usage
    moving="latest"
    immutable="$version $commit_tag"
    ;;
  *) usage ;;
esac

rows="$(mktemp)"
trap 'rm -f "$rows"' EXIT
broken=0

# row <image> <tag> <status> <digest> <size>
row() { printf '| %s | %s | %s | %s | %s |\n' "$1" "$2" "$3" "$4" "$5" >>"$rows"; }

size_of() { # image -> human size of the local image
  bytes="$(docker image inspect -f '{{.Size}}' "$1:ci" 2>/dev/null || true)"
  case "$bytes" in
    '' | *[!0-9]*) echo "unknown" ;;
    *) echo "$((bytes / 1048576)) MiB" ;;
  esac
}

digest_of() { # ref -> sha256:... or unknown
  d="$(docker buildx imagetools inspect "$1" --format '{{.Manifest.Digest}}' 2>/dev/null || true)"
  echo "${d:-unknown}"
}

# lookup <ref>: sets LOOKUP to present | absent | error
lookup() {
  out="$(docker buildx imagetools inspect "$1" 2>&1)"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    LOOKUP=present
  elif printf '%s' "$out" | grep -qiE 'not found|manifest unknown|name unknown'; then
    LOOKUP=absent
  else
    LOOKUP=error
    echo "lookup of $1 failed: $(printf '%s' "$out" | tail -n 1)" >&2
  fi
}

revision_of() { # ref -> revision label or empty
  docker buildx imagetools inspect "$1" --format '{{json .Image}}' 2>/dev/null |
    sed -n 's/.*"org.opencontainers.image.revision": *"\([^"]*\)".*/\1/p' | head -n 1
}

push_tag() { # image tag -> publishes; records the row; returns 0/1
  ref="$REGISTRY/$1:$2"
  if docker tag "$1:ci" "$ref" && docker push "$ref" >/dev/null; then
    row "$1" "$2" published "$(digest_of "$ref")" "$(size_of "$1")"
    echo "published $ref"
    return 0
  fi
  row "$1" "$2" failed - "$(size_of "$1")"
  echo "push of $ref failed" >&2
  return 1
}

wave1() {
  for image in $IMAGES; do
    for tag in $immutable; do
      ref="$REGISTRY/$image:$tag"
      lookup "$ref"
      case "$LOOKUP" in
        error)
          row "$image" "$tag" failed - "$(size_of "$image")"
          return 1
          ;;
        absent)
          push_tag "$image" "$tag" || return 1
          ;;
        present)
          if [ "$kind" = version ] && [ "$tag" = "$version" ]; then
            row "$image" "$tag" refused "$(digest_of "$ref")" "$(size_of "$image")"
            echo "refused: $ref already exists and version tags are immutable" >&2
            return 1
          fi
          existing="$(revision_of "$ref")"
          if [ -n "$REVISION" ] && [ "$existing" = "$REVISION" ]; then
            row "$image" "$tag" kept "$(digest_of "$ref")" "$(size_of "$image")"
            echo "kept $ref (same revision)"
          else
            row "$image" "$tag" failed "$(digest_of "$ref")" "$(size_of "$image")"
            echo "$ref exists with revision '${existing:-unknown}', expected '${REVISION:-unset}'" >&2
            return 1
          fi
          ;;
      esac
    done
  done
}

wave2() {
  for image in $IMAGES; do
    push_tag "$image" "$moving" || return 1
  done
}

if wave1; then
  wave2 || broken=1
else
  broken=1
fi

table="$(
  printf '### Published images\n\n| image | tag | result | digest | size |\n|---|---|---|---|---|\n'
  cat "$rows"
)"
printf '%s\n' "$table"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '%s\n' "$table" >>"$GITHUB_STEP_SUMMARY"
fi

if [ "$broken" -ne 0 ] || grep -qE '\| (failed|refused) \|' "$rows"; then
  exit 1
fi
exit 0
