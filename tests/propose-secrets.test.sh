#!/bin/sh
set -eu

root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d "${TMPDIR:-/tmp}/gitops-secrets.XXXXXXXX")
trap 'rm -f "$dir/script" "$dir/stdout" "$dir/stderr"; rmdir "$dir"' EXIT

yq -r '.jobs.propose.steps[] | select(.name == "Validate GitHub App credentials") | .run' \
  "$root/.github/workflows/propose-gitops.yml" > "$dir/script"

run_case() {
  env -i PATH=/usr/bin:/bin APP_CLIENT_ID="$1" APP_PRIVATE_KEY="$2" \
    /bin/bash "$dir/script" > "$dir/stdout" 2> "$dir/stderr"
}

run_case example-client example-private-key
if run_case '' example-private-key; then
  echo 'Missing client ID must fail' >&2
  exit 1
fi
grep -F 'GitHub App client ID and private key are required' "$dir/stderr" >/dev/null
if grep -F 'example-private-key' "$dir/stdout" "$dir/stderr" >/dev/null; then
  echo 'Credential values must not appear in output' >&2
  exit 1
fi
if run_case example-client ''; then
  echo 'Missing private key must fail' >&2
  exit 1
fi
grep -F 'GitHub App client ID and private key are required' "$dir/stderr" >/dev/null
if grep -F 'example-client' "$dir/stdout" "$dir/stderr" >/dev/null; then
  echo 'Credential values must not appear in output' >&2
  exit 1
fi
echo 'GitOps credential validation tests passed'
