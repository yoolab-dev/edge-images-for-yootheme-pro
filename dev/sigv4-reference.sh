#!/usr/bin/env bash
# Regenerates tests/fixtures/sigv4/*.json: requests signed by the AWS CLI (independent SigV4
# implementation) against a local capture server, with fake credentials. tests/Unit/SigV4Test.php
# re-signs each one with YooEdge\R2\SigV4 and expects the same Authorization header.
#
# Usage: dev/sigv4-reference.sh [port]   (needs the aws CLI v2; nothing leaves 127.0.0.1)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
port="${1:-8472}"
out="$root/tests/fixtures/sigv4"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
printf 'hello r2' > "$work/body.bin"

export AWS_ACCESS_KEY_ID=AKIDEXAMPLE AWS_SECRET_ACCESS_KEY='wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY' \
    AWS_DEFAULT_REGION=auto AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null

capture() { # capture <name> <aws args...>
    local name="$1"; shift
    python3 -I "$root/dev/sigv4-capture.py" "$port" "$out/$name.json" &
    local pid=$!
    sleep 0.5
    aws "$@" --endpoint-url "http://127.0.0.1:$port" >/dev/null 2>&1 || true
    wait "$pid"
    echo "sigv4-reference: $out/$name.json"
}

capture put-object s3api put-object --bucket edge-test --key 'xx/photo-1a2b3c4d.webp' \
    --body "$work/body.bin" --content-type image/webp --cache-control 'public, max-age=31536000, immutable'
capture head-object-encoded s3api head-object --bucket edge-test --key 'xx/foto ação+1-9f8e7d6c.jpg'
