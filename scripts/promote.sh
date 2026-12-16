#!/usr/bin/env bash
# Promote the images running in test to prod (INF-4.4, ADR-0007): copy each image's tag and digest from
# environments/test/kustomization.yaml into environments/prod/kustomization.yaml. Only the images prod already
# lists are promoted (backend and frontend); test-only images such as PostgreSQL stay in test.
#
#   scripts/promote.sh            # prod gets test's tags (main-<sha>) and digests
#   scripts/promote.sh 1.4.0      # prod gets tag 1.4.0; it must exist in GHCR and resolve to test's digest
#   IMAGES=atlas-backend scripts/promote.sh 1.4.0   # only these images (space-separated names without registry)
#   DIGEST=sha256:… IMAGES=atlas-backend scripts/promote.sh 1.4.0
#                                 # one image, pinned to the digest test ran when the release was made (the app repos'
#                                 # release workflow checked that), even if test has moved on since; 1.4.0 must resolve to it
#   VERIFY_REGISTRY=0 scripts/promote.sh   # skip the GHCR lookups (offline); CI always verifies
#   scripts/promote.sh --compare <file>    # only print the table of prod images that differ from <file>
#
# Edits the prod overlay in place and prints a Markdown summary (for the PR body) on stdout; exits 0 without a change
# when prod already runs test's images. Review and merge through a PR, then sync atlas-prod manually
# (docs/runbooks/promotion.md). The GitHub workflow promote.yml runs this script and opens the PR.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_FILE="${TEST_FILE:-$ROOT_DIR/environments/test/kustomization.yaml}"
PROD_FILE="${PROD_FILE:-$ROOT_DIR/environments/prod/kustomization.yaml}"
VERIFY_REGISTRY="${VERIFY_REGISTRY:-1}"
VERSION="${1:-}"

die() {
  printf 'promote: %s\n' "$*" >&2
  exit 1
}

[[ "$VERSION" == --compare ]] || [[ $# -le 1 ]] || die "usage: scripts/promote.sh [X.Y.Z] | --compare <file>"
[[ -z "$VERSION" || "$VERSION" == --compare || "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  die "version '$VERSION' is not X.Y.Z"
if [[ -n "${DIGEST:-}" && "$VERSION" != --compare ]]; then
  [[ "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] || die "DIGEST '$DIGEST' is not sha256:<64 hex>"
  [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "${IMAGES:-}" =~ ^[a-z0-9-]+$ ]] ||
    die "DIGEST needs a version X.Y.Z and exactly one image in IMAGES"
fi

# Prints "<newTag> <digest>" of the image <name> in the `images:` list of <file> (empty fields as "-").
image_ref() { # <file> <name>
  awk -v want="$2" '
    /^images:/ { in_images = 1; next }
    in_images && /^[^ #]/ { in_images = 0 }
    !in_images { next }
    /^  - name: / { name = $3; next }
    name == want && /^    newTag: / { tag = $2 }
    name == want && /^    digest: / { digest = $2 }
    END { printf "%s %s\n", (tag == "" ? "-" : tag), (digest == "" ? "-" : digest) }
  ' "$1"
}

# Names of the images in the `images:` list of <file>.
image_names() { # <file>
  awk '/^images:/ { in_images = 1; next } in_images && /^[^ #]/ { in_images = 0 } in_images && /^  - name: / { print $3 }' "$1"
}

# Rewrites the entry <name> of <file> to newTag <tag> and digest <digest>, keeping every other line as it is.
set_image() { # <file> <name> <tag> <digest>
  local out
  out="$(mktemp)"
  awk -v want="$2" -v tag="$3" -v digest="$4" '
    /^images:/ { in_images = 1 }
    in_images && /^[^ #]/ && !/^images:/ { in_images = 0 }
    in_images && /^  - name: / {
      name = $3
      print
      if (name == want) { print "    newTag: " tag; print "    digest: " digest; done = 1 }
      next
    }
    in_images && name == want && (/^    newTag: / || /^    digest: /) { next }
    { print }
    END { if (!done) exit 3 }
  ' "$1" > "$out" || { rm -f "$out"; die "no image $2 in $1"; }
  cat "$out" > "$1"
  rm -f "$out"
}

# Prints the digest GHCR serves for <repository> (owner/name) and <reference> (tag or digest); anonymous pull,
# the packages are public. Empty when the reference does not exist.
registry_digest() { # <repository> <reference>
  local token
  token="$(curl -fsS --max-time 20 "https://ghcr.io/token?scope=repository:$1:pull" |
    sed -n 's/.*"token":"\([^"]*\)".*/\1/p')" || die "no GHCR token for $1"
  curl -sS --max-time 20 -o /dev/null -D - -I \
    -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "https://ghcr.io/v2/$1/manifests/$2" |
    tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" { print $2 }'
}

# --compare <file>: the table of every prod image whose tag or digest differs from <file> (e.g. prod on main), for
# a promotion PR that collects several runs. Changes nothing.
if [[ "$VERSION" == --compare ]]; then
  [[ $# -eq 2 && -f "$2" ]] || die "usage: scripts/promote.sh --compare <file>"
  printf '| Image | prod before | prod after |\n|---|---|---|\n'
  while read -r name; do
    read -r before_tag before_digest < <(image_ref "$2" "$name")
    read -r after_tag after_digest < <(image_ref "$PROD_FILE" "$name")
    [[ "$before_tag" != "$after_tag" || "$before_digest" != "$after_digest" ]] || continue
    before="$before_tag"
    [[ "$before_digest" == "-" ]] || before="$before_tag@$before_digest"
    after="$after_tag"
    [[ "$after_digest" == "-" ]] || after="$after_tag@$after_digest"
    printf '%s\n' "| \`$name\` | \`$before\` | \`$after\` |"
  done < <(image_names "$PROD_FILE")
  exit 0
fi

# Resolve and verify every image first, so a failure leaves prod untouched.
names=()
tags=()
digests=()
while read -r name; do
  if [[ -n "${IMAGES:-}" && " $IMAGES " != *" ${name##*/} "* ]]; then
    continue
  fi
  read -r test_tag test_digest < <(image_ref "$TEST_FILE" "$name")
  [[ "$test_tag" != "-" ]] || die "$name is not in $TEST_FILE"
  [[ "$test_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || die "$name in test has no digest; prod requires one (ADR-0007)"

  tag="${VERSION:-$test_tag}"
  digest="${DIGEST:-$test_digest}"
  if [[ "$VERIFY_REGISTRY" == 1 ]]; then
    [[ "$name" == ghcr.io/* ]] || die "$name is not in GHCR; cannot verify it"
    repository="${name#ghcr.io/}"
    [[ "$(registry_digest "$repository" "$digest")" == "$digest" ]] ||
      die "$name@$digest is not in GHCR"
    resolved="$(registry_digest "$repository" "$tag")"
    [[ "$resolved" == "$digest" ]] ||
      die "$name:$tag resolves to '${resolved:-nothing}', not to $digest${VERSION:+; tag the tested digest as $VERSION first}"
  fi
  names+=("$name")
  tags+=("$tag")
  digests+=("$digest")
done < <(image_names "$PROD_FILE")

[[ ${#names[@]} -gt 0 ]] || die "no images to promote (IMAGES='${IMAGES:-}')"

summary=()
changed=0
for i in "${!names[@]}"; do
  name="${names[$i]}" tag="${tags[$i]}" digest="${digests[$i]}"
  read -r prod_tag prod_digest < <(image_ref "$PROD_FILE" "$name")
  if [[ "$prod_tag" == "$tag" && "$prod_digest" == "$digest" ]]; then
    summary+=("| \`$name\` | \`$prod_tag\` | unchanged |")
    continue
  fi
  set_image "$PROD_FILE" "$name" "$tag" "$digest"
  read -r new_tag new_digest < <(image_ref "$PROD_FILE" "$name")
  [[ "$new_tag" == "$tag" && "$new_digest" == "$digest" ]] || die "rewriting $name in $PROD_FILE failed"
  before="$prod_tag"
  [[ "$prod_digest" == "-" ]] || before="$prod_tag@$prod_digest"
  summary+=("| \`$name\` | \`$before\` | \`$tag@$digest\` |")
  changed=$((changed + 1))
done

printf '| Image | prod before | prod after |\n|---|---|---|\n'
printf '%s\n' "${summary[@]}"
if [[ $changed -eq 0 ]]; then
  printf '\nprod already runs these images of test; nothing to promote.\n'
fi
