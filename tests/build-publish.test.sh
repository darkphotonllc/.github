#!/bin/sh
set -eu

root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d "${TMPDIR:-/tmp}/ecr-workflow.XXXXXXXX")
trap 'rm -f "$dir/aws" "$dir/docker" "$dir/script" "$dir/output" "$dir/stdout" "$dir/stderr"; rmdir "$dir"' EXIT

yq -r '.jobs.publish.steps[] | select(.id == "existing") | .run' \
  "$root/.github/workflows/build-publish.yml" > "$dir/script"
cat > "$dir/aws" <<'EOF'
#!/bin/sh
case "$TEST_AWS" in
  missing) echo 'ImageNotFoundException' >&2; exit 1 ;;
  denied) echo 'AccessDeniedException' >&2; exit 1 ;;
  *) echo "$TEST_DIGEST" ;;
esac
EOF
cat > "$dir/docker" <<'EOF'
#!/bin/sh
if [ "$1" = pull ] && [ -n "$TEST_FAIL_PLATFORM" ] && [ "$3" = "$TEST_FAIL_PLATFORM" ]; then
  echo 'platform unavailable' >&2
  exit 1
fi
case "$*" in
  *org.opencontainers.image.revision*) echo "$TEST_IMAGE_REVISION" ;;
  *org.opencontainers.image.source*) echo "$TEST_IMAGE_SOURCE" ;;
esac
EOF
chmod +x "$dir/aws" "$dir/docker"
digest="sha256:$(printf '%064d' 0)"
revision=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
source=https://github.com/example/site

run_case() {
  : > "$dir/output"
  env -i PATH="$dir:/usr/bin:/bin" GITHUB_OUTPUT="$dir/output" REPOSITORY=site \
    IMAGE=123456789012.dkr.ecr.us-east-1.amazonaws.com/site TAG=v0.2.0 \
    SOURCE="$source" REVISION="$revision" PLATFORMS=linux/amd64,linux/arm64 \
    TEST_AWS="$1" TEST_DIGEST="$digest" TEST_IMAGE_REVISION="$2" \
    TEST_IMAGE_SOURCE="$3" TEST_FAIL_PLATFORM="$4" \
    /bin/bash "$dir/script" > "$dir/stdout" 2> "$dir/stderr"
}

run_case missing "$revision" "$source" ''
grep -Fx 'digest=' "$dir/output" >/dev/null
run_case exists "$revision" "$source" ''
grep -Fx "digest=$digest" "$dir/output" >/dev/null

if run_case exists other "$source" ''; then
  echo 'Different revision must fail' >&2
  exit 1
fi
grep -F 'different source or revision' "$dir/stderr" >/dev/null
if run_case exists "$revision" https://github.com/example/other ''; then
  echo 'Different source must fail' >&2
  exit 1
fi
grep -F 'different source or revision' "$dir/stderr" >/dev/null
if run_case denied "$revision" "$source" ''; then
  echo 'Registry access failure must fail' >&2
  exit 1
fi
grep -F 'AccessDeniedException' "$dir/stderr" >/dev/null
if run_case exists "$revision" "$source" linux/arm64; then
  echo 'Missing platform must fail' >&2
  exit 1
fi
grep -F 'platform unavailable' "$dir/stderr" >/dev/null
echo 'ECR retry tests passed'
