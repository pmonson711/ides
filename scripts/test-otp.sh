#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -gt 1 ]]; then
    printf 'Usage: %s [otp-version]\n' "$0" >&2
    exit 2
fi

otp_version="${1:-28.3.1}"
rebar_version="${REBAR_VERSION:-3.28.0}"
root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export MISE_DATA_DIR="${MISE_DATA_DIR:-${HOME}/.local/share/mise}"
run_rebar=(mise exec "erlang@${otp_version}" "rebar@${rebar_version}" -- rebar3)

export REBAR_BASE_DIR="${root_dir}/_build/otp-${otp_version}"
cd "${root_dir}"

printf '\n==> Testing OTP %s with rebar3 %s\n' "${otp_version}" "${rebar_version}"
"${run_rebar[@]}" do clean, compile, fmt --check, xref, eunit --cover, cover -v, ct, lint
"${run_rebar[@]}" as test escriptize

if [[ "${RUN_DIALYZER:-1}" == "1" ]]; then
    "${run_rebar[@]}" dialyzer
fi

if [[ "${RUN_EQWALIZER:-1}" == "1" ]]; then
    mise exec "erlang@${otp_version}" "rebar@${rebar_version}" \
        github:WhatsApp/erlang-language-platform@2026-11-20 -- \
        elp eqwalize-all --bail-on-error
fi

export REBAR_BASE_DIR="${root_dir}/examples/demo_app/_build/otp-${otp_version}"
cd "${root_dir}/examples/demo_app"
"${run_rebar[@]}" do clean, compile, ct
