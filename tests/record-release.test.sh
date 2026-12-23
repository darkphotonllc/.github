#!/bin/sh
set -eu

root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d "${TMPDIR:-/tmp}/release-workflow.XXXXXXXX")
trap 'rm -f "$dir/git" "$dir/script" "$dir/log" "$dir/stdout" "$dir/stderr"; rmdir "$dir"' EXIT

yq -r '.jobs.tag.steps[] | select(.name == "Create the immutable Git release tag") | .run' \
  "$root/.github/workflows/record-release.yml" > "$dir/script"
cat > "$dir/git" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$TEST_LOG"
case "$*" in
  'rev-parse --verify --quiet '*)
    [ "$TEST_STATE" != missing ] ;;
  'rev-parse '*)
    if [ "$TEST_STATE" = same ]; then echo "$SHA"; else echo other; fi ;;
esac
EOF
chmod +x "$dir/git"
sha=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

run_case() {
  : > "$dir/log"
  env -i PATH="$dir:/usr/bin:/bin" TEST_LOG="$dir/log" TEST_STATE="$1" \
    VERSION=0.2.0 SHA="$sha" /bin/bash "$dir/script" > "$dir/stdout" 2> "$dir/stderr"
}

run_case missing
grep -Fx "tag v0.2.0 $sha" "$dir/log" >/dev/null
grep -Fx 'push origin refs/tags/v0.2.0' "$dir/log" >/dev/null
run_case same
if grep -q '^push ' "$dir/log"; then
  echo 'An existing matching tag must not be pushed again' >&2
  exit 1
fi
if run_case different; then
  echo 'An existing tag on a different commit must fail' >&2
  exit 1
fi
grep -F 'already points to another commit' "$dir/stderr" >/dev/null
echo 'Git release tag tests passed'
