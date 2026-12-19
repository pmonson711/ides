#!/usr/bin/env bash
set -euo pipefail

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
spec_dir="${root_dir}/spec/tla"
java_version="${JAVA_VERSION:-27.0.1.1+4}"
tla_version="${TLA_VERSION:-1.8.0}"
tla_sha256="${TLA_SHA256:-b6cd3c359d6b9f5ee8af6699fb8e0e87606cbbff644954fbe79fd8f4b68da6f7}"
export MISE_DATA_DIR="${MISE_DATA_DIR:-${HOME}/.local/share/mise}"

if [[ -n "${TLA2TOOLS_JAR:-}" && -n "${TLA_SHA256+x}" ]]; then
    jar="${TLA2TOOLS_JAR}"
else
    if [[ -n "${TLA2TOOLS_JAR:-}" ]]; then
        printf 'Ignoring TLA2TOOLS_JAR because TLA_SHA256 was not also provided\n' >&2
    fi
    jar="${root_dir}/_build/tools/tla2tools-${tla_version}.jar"
    if [[ ! -f "${jar}" ]]; then
        mkdir -p "$(dirname "${jar}")"
        curl -fsSL \
            "https://github.com/tlaplus/tlaplus/releases/download/v${tla_version}/tla2tools.jar" \
            -o "${jar}"
    fi
fi

printf '%s  %s\n' "${tla_sha256}" "${jar}" | sha256sum -c -
classpath="${jar}"
if [[ -n "${DTLA_LIB:-}" ]]; then
    classpath="${classpath}:${DTLA_LIB}"
elif [[ -d "${HOME}/.local/opt/tla-toolbox/CommunityModules/modules" ]]; then
    classpath="${classpath}:${HOME}/.local/opt/tla-toolbox/CommunityModules/modules"
fi

log_dir="${root_dir}/_build/tla"
mkdir -p "${log_dir}"

if [[ "$#" -gt 0 ]]; then
    models=("$@")
else
    shopt -s nullglob
    configs=("${spec_dir}"/MC*.cfg)
    models=()
    for config in "${configs[@]}"; do
        models+=("$(basename "${config}" .cfg)")
    done
fi

if [[ "${#models[@]}" -eq 0 ]]; then
    printf 'No TLA+ model configurations found\n' >&2
    exit 1
fi

for model in "${models[@]}"; do
    log="${log_dir}/${model}.log"
    printf '\n==> TLC %s\n' "${model}"
    set +e
    (
        cd "${spec_dir}"
        mise exec "java@${java_version}" -- java -XX:+UseParallelGC \
            -cp "${classpath}" tlc2.TLC -config "${model}.cfg" "${model}.tla"
    ) >"${log}" 2>&1
    tlc_status=$?
    set -e

    if [[ "${model}" == *ExpectedFailure ]]; then
        if [[ "${tlc_status}" -ne 12 ]] || \
            ! grep -Eq 'Error: Invariant .*violated|Error: Invariant .*is violated' "${log}"; then
            printf 'Expected an invariant-violation witness for %s (TLC status %s)\n' \
                "${model}" "${tlc_status}" >&2
            tail -100 "${log}" >&2
            exit 1
        fi
        grep -m1 -E 'Error: Invariant .*violated|Error: Invariant .*is violated' "${log}"
    else
        if [[ "${tlc_status}" -ne 0 ]] || \
            ! grep -q 'Model checking completed. No error has been found.' "${log}"; then
            printf 'TLC failed for %s (status %s)\n' "${model}" "${tlc_status}" >&2
            tail -100 "${log}" >&2
            exit 1
        fi
        grep -E 'Model checking completed|Finished in' "${log}" | tail -2
    fi
done
