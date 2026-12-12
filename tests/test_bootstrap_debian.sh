#!/usr/bin/env bash
set -Eeuo pipefail

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
[[ "$(id -u)" -ne 0 ]] || { printf '[FAIL] Bootstrap test must run as an ordinary user.\n' >&2; exit 1; }
[[ -r /etc/os-release ]] || { printf '[FAIL] Missing /etc/os-release.\n' >&2; exit 1; }
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == 'debian' && ( "${VERSION_ID:-}" == '12' || "${VERSION_ID:-}" == '13' ) ]] \
  || { printf '[FAIL] Bootstrap integration test requires Debian 12 or 13.\n' >&2; exit 1; }

test_root="$(mktemp -d -t gns3-debian-bootstrap.XXXXXX)"
cleanup() {
  case "${test_root}" in
    /tmp/gns3-debian-bootstrap.*) rm -rf -- "${test_root}" ;;
  esac
}
trap cleanup EXIT

fixture_repo="${test_root}/fixture-repo"
install_dir="${test_root}/installed"
test_home="${test_root}/home"
mkdir -p -- "${fixture_repo}/scripts/lib" "${test_home}"

printf '%s\n' \
  '#!/usr/bin/env bash' \
  'set -Eeuo pipefail' \
  'printf "%s\n" "${GNS3_SOURCE_COMMIT:?}" > "${HOME}/bootstrap-revision"' \
  'printf "%s\n" "$*" > "${HOME}/bootstrap-arguments"' \
  > "${fixture_repo}/setup.sh"
printf '%s\n' '# non-empty logging fixture' > "${fixture_repo}/scripts/lib/logging.sh"

git -C "${fixture_repo}" init --initial-branch main --quiet
git -C "${fixture_repo}" config user.name 'GNS3 CI'
git -C "${fixture_repo}" config user.email 'gns3-ci@example.invalid'
git -C "${fixture_repo}" add setup.sh scripts/lib/logging.sh
git -C "${fixture_repo}" commit --quiet -m 'Initial fixture'

run_bootstrap() {
  HOME="${test_home}" \
  GNS3_REPO_URL="file://${fixture_repo}" \
  GNS3_INSTALL_DIR="${install_dir}" \
    bash "${project_root}/bootstrap.sh" --yes
}

run_bootstrap
expected_revision="$(git -C "${fixture_repo}" rev-parse HEAD)"
[[ "$(cat "${test_home}/bootstrap-revision")" == "${expected_revision}" ]]
[[ "$(cat "${test_home}/bootstrap-arguments")" == '--yes' ]]
[[ "$(git -C "${install_dir}" remote get-url origin)" == "file://${fixture_repo}" ]]

printf '%s\n' '# updated fixture' >> "${fixture_repo}/setup.sh"
git -C "${fixture_repo}" add setup.sh
git -C "${fixture_repo}" commit --quiet -m 'Update fixture'
run_bootstrap
updated_revision="$(git -C "${fixture_repo}" rev-parse HEAD)"
[[ "${updated_revision}" != "${expected_revision}" ]]
[[ "$(cat "${test_home}/bootstrap-revision")" == "${updated_revision}" ]]
[[ "$(git -C "${install_dir}" rev-parse HEAD)" == "${updated_revision}" ]]

printf '%s\n' '# user edit' >> "${install_dir}/setup.sh"
for state in unstaged staged; do
  if [[ "${state}" == staged ]]; then git -C "${install_dir}" add setup.sh; fi
  if run_bootstrap >"${test_root}/dirty.log" 2>&1; then
    printf '[FAIL] Загрузчик принял изменённую копию.\n' >&2
    exit 1
  fi
  grep -Fq 'локальные изменения' "${test_root}/dirty.log"
  grep -Fq '# user edit' "${install_dir}/setup.sh"
done

printf '[OK] Debian bootstrap cloned, executed and updated the test kit.\n'
