#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=../scripts/lib/debian_packages.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../scripts/lib/debian_packages.sh"
packages=("${base_packages[@]}" "${full_packages[@]}" "${virt_tool_packages[@]}" wireshark wireshark-common mtools)

failures=0
for package_name in "${packages[@]}"; do
  candidate="$(LC_ALL=C apt-cache policy "${package_name}" | awk '/^[[:space:]]*Candidate:/ {print $2; exit}')"
  if [[ -n "${candidate}" && "${candidate}" != '(none)' ]]; then
    printf '[OK] %s: %s\n' "${package_name}" "${candidate}"
  else
    printf '[FAIL] Нет APT-кандидата: %s\n' "${package_name}" >&2
    failures=$((failures + 1))
  fi
done

((failures == 0))
