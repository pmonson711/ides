#!/usr/bin/env bash
set -euo pipefail

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ "$#" -gt 0 ]]; then
    versions=("$@")
else
    versions=(27.3.4.15 28.3.1 29.0.6)
fi

for version in "${versions[@]}"; do
    "${root_dir}/scripts/test-otp.sh" "${version}"
done
