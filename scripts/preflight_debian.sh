#!/usr/bin/env bash
set -uo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib/common.sh
source "${script_dir}/lib/common.sh"
project_root="$(cd -- "${script_dir}/.." && pwd -P)"
# shellcheck source=../config/lab.conf
source "${project_root}/config/lab.conf"

profile="${DEFAULT_PROFILE:-dynamips}"
images_dir="${project_root}/images"
require_images=0
skip_network=0
failures=0
warnings=0
check_wireshark=1
check_virt_tools=1
check_extra_tools=1

usage() {
  cat <<'EOF'
Использование:
  ./scripts/preflight_debian.sh [параметры]

Параметры:
  --profile dynamips|full  Проверяемый профиль (по умолчанию из config/lab.conf).
  --images-dir DIR         Каталог с IOS/QEMU-образами.
  --require-images         Считать отсутствие образов критической ошибкой.
  --skip-network           Не проверять доступ к GitHub и PyPI.
  --skip-wireshark         Не проверять рекомендуемый Wireshark.
  --skip-virt-tools        Не проверять дополнительные средства виртуализации.
  --skip-extra-tools       Не проверять дополнительные утилиты.
  --minimal                Проверить только обязательные компоненты.
  -h, --help               Показать справку.
EOF
}

ok() { pass "$*"; }
bad() { error "$*"; failures=$((failures + 1)); }
note() { warn "$*"; warnings=$((warnings + 1)); }

while (($#)); do
  case "$1" in
    --profile)
      (($# >= 2)) || die 'После --profile требуется значение.'
      profile="$2"
      shift
      ;;
    --images-dir)
      (($# >= 2)) || die 'После --images-dir требуется путь.'
      images_dir="$2"
      shift
      ;;
    --require-images) require_images=1 ;;
    --skip-network) skip_network=1 ;;
    --skip-wireshark) check_wireshark=0 ;;
    --skip-virt-tools) check_virt_tools=0 ;;
    --skip-extra-tools) check_extra_tools=0 ;;
    --minimal)
      check_wireshark=0
      check_virt_tools=0
      check_extra_tools=0
      ;;
    -h|--help) usage; exit 0 ;;
    *) die "Неизвестный параметр: $1" ;;
  esac
  shift
done

validate_profile "${profile}"
banner
section 'Предварительная проверка'
info "Профиль: ${profile}"
info "Каталог образов: ${images_dir}"

if [[ "${profile}" == 'full' ]]; then
  if command -v python3 >/dev/null 2>&1; then
    if ! python3 "${project_root}/scripts/prepare_images.py" --check --images-dir "${images_dir}"; then
      bad 'Проверка контрольной суммы IOSvL2 завершилась ошибкой.'
    fi
  else
    note 'Для сборки комплектного образа IOSvL2 потребуется Python 3.'
  fi
fi

if ((EUID == 0)); then
  bad 'Запуск от root запрещён; используйте обычного пользователя с sudo.'
else
  ok "Запуск от пользователя ${USER:-$(id -un)}."
fi

if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  source /etc/os-release
  if [[ "${ID:-}" == 'debian' ]]; then
    case "${VERSION_ID:-}" in
      12|13) ok "Обнаружена ${PRETTY_NAME:-Debian}." ;;
      *) bad "Комплект рассчитан на Debian 12/13; обнаружена версия ${VERSION_ID:-неизвестна}." ;;
    esac
  else
    bad "Обнаружена ${PRETTY_NAME:-неизвестная ОС}; требуется Debian 12 или 13."
  fi
else
  bad 'Файл /etc/os-release недоступен.'
fi

arch="$(uname -m 2>/dev/null || true)"
debian_arch="$(dpkg --print-architecture 2>/dev/null || true)"
if [[ "${arch}" == 'x86_64' && "${debian_arch}" == 'amd64' ]]; then
  ok 'Архитектура Debian amd64 / x86_64.'
else
  bad "Требуется Debian amd64; обнаружено ${debian_arch:-неизвестно} / ${arch:-неизвестно}."
fi

for command_name in sudo apt-get apt-cache dpkg dpkg-query getent awk grep sed find systemctl; do
  command -v "${command_name}" >/dev/null 2>&1 \
    && ok "Команда ${command_name} доступна." \
    || bad "Не найдена обязательная команда ${command_name}."
done

if [[ -d /run/systemd/system ]]; then
  ok 'Станция работает под управлением systemd.'
else
  bad 'Для рабочей станции требуется загруженная systemd; контейнер или chroot не подходит для запуска стенда.'
fi
if command -v systemd-detect-virt >/dev/null 2>&1 \
    && systemd-detect-virt --quiet --container; then
  bad 'Контейнеры и WSL не поддерживаются; требуется рабочая станция Debian или полноценная виртуальная машина.'
fi

if command -v sudo >/dev/null 2>&1; then
  if sudo -n true 2>/dev/null; then
    ok 'sudo готов к работе без повторного запроса пароля.'
  else
    note 'sudo запросит пароль пользователя во время установки; право sudo должно быть настроено администратором.'
  fi
fi

cpu_threads="$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '0')"
ram_mib="$(awk '/MemTotal:/ {printf "%d", $2 / 1024}' /proc/meminfo 2>/dev/null || printf '0')"

((cpu_threads >= 8)) && ok "Потоков CPU: ${cpu_threads}." || bad "Требуется минимум 8 потоков CPU, найдено ${cpu_threads}."
((ram_mib >= 15000)) && ok "ОЗУ: ${ram_mib} МиБ." || bad "Требуется 16 ГБ ОЗУ, найдено ${ram_mib} МиБ."
# Суммарный запас 50 ГиБ. На общем разделе складываем бюджеты один раз.
declare -A disk_required=() disk_path=() disk_targets=()
reserve_disk() {
  local target="$1" mib="$2" path id
  path="$(realpath -m -- "${target}")" || { bad "Не удалось определить путь ${target}."; return; }
  while [[ ! -d "${path}" ]]; do path="$(dirname -- "${path}")"; done
  id="$(stat -Lc '%d' -- "${path}")" || { bad "Не удалось определить раздел ${target}."; return; }
  disk_required[${id}]=$(( ${disk_required[${id}]:-0} + mib ))
  disk_path[${id}]="${path}"
  disk_targets[${id}]="${disk_targets[${id}]:-} ${target}"
}
reserve_disk /usr 5120
reserve_disk /var/cache/apt/archives 2048
reserve_disk /opt/gns3/images 1024
reserve_disk "${TMPDIR:-/tmp}" 2048
reserve_disk "${HOME}/.local" 2048
reserve_disk "${images_dir}" 512
reserve_disk "${HOME}/GNS3/projects" 38400
for id in "${!disk_required[@]}"; do
  free_kib="$(df -k --output=avail -- "${disk_path[${id}]}" | awk 'NR==2 {print $1}')"
  if [[ "${free_kib}" =~ ^[0-9]+$ ]]; then
    disk_message="Пути:${disk_targets[${id}]}; свободно $((free_kib / 1024)) МиБ, требуется ${disk_required[${id}]} МиБ."
    ((free_kib >= disk_required[$id] * 1024)) && ok "${disk_message}" || bad "${disk_message}"
  else
    bad "Не удалось определить свободное место для:${disk_targets[${id}]}."
  fi
done

if [[ "${profile}" == 'full' ]]; then
  if grep -Eq '(vmx|svm)' /proc/cpuinfo 2>/dev/null; then
    ok 'VT-x/AMD-V доступна процессору.'
  else
    bad 'Для профиля full не обнаружена VT-x/AMD-V; проверьте BIOS/UEFI.'
  fi
else
  ok 'Профиль dynamips не требует KVM.'
fi

package_known() {
  local package_name="$1"
  if dpkg-query -W -f='${Status}\n' "${package_name}" 2>/dev/null | grep -Fxq 'install ok installed'; then
    return 0
  fi
  LC_ALL=C apt-cache policy "${package_name}" 2>/dev/null \
    | awk '/^[[:space:]]*Candidate:/ {if ($2 != "(none)") found=1} END {exit !found}'
}

section 'Пакеты в подключённых репозиториях'
# shellcheck source=lib/debian_packages.sh
source "${script_dir}/lib/debian_packages.sh"

packages=("${base_packages[@]}")
[[ "${profile}" == 'full' ]] && packages+=("${full_packages[@]}")

if command -v apt-cache >/dev/null 2>&1 && command -v dpkg-query >/dev/null 2>&1; then
  for package_name in "${packages[@]}"; do
    if package_known "${package_name}"; then
      ok "Пакет доступен: ${package_name}."
    else
      note "В локальном индексе APT нет кандидата для ${package_name}. После подтверждения мастер обновит индекс и проверит обязательные пакеты."
    fi
  done

  if ((check_wireshark)); then
    if package_known wireshark && package_known wireshark-common; then
      ok 'Рекомендуемый Wireshark доступен.'
    else
      note 'Не найдены рекомендуемые пакеты wireshark/wireshark-common.'
    fi
  fi

  if [[ "${profile}" == 'full' ]] && ((check_virt_tools)); then
    for package_name in "${virt_tool_packages[@]}"; do
      package_known "${package_name}" \
        && ok "Рекомендуемый пакет доступен: ${package_name}." \
        || note "Не найден рекомендуемый пакет: ${package_name}."
    done
  fi

  if ((check_extra_tools)); then
    package_known mtools \
      && ok 'Дополнительный пакет доступен: mtools.' \
      || note 'Не найден дополнительный пакет mtools.'
  fi
fi

if ((skip_network)); then
  note 'Проверка сети пропущена параметром --skip-network.'
else
  section 'Доступ к источникам установки'
  if command -v curl >/dev/null 2>&1; then
    for url in https://github.com/GNS3 https://pypi.org/simple/gns3-server/; do
      if curl -fsIL --max-time 15 "${url}" >/dev/null 2>&1; then
        ok "Доступен ${url}"
      else
        bad "Нет доступа к ${url}"
      fi
    done
  else
    note 'curl ещё не установлен; проверка сети будет повторена установщиком.'
  fi
fi

find_image() {
  local filename="$1"
  [[ -d "${images_dir}" ]] || return 1
  find "${images_dir}" -type f -name "${filename}" -print -quit 2>/dev/null | grep -q .
}

check_image_with_md5() {
  local filename="$1" image_path md5_path
  image_path="$(find "${images_dir}" -type f -name "${filename}" -print -quit 2>/dev/null || true)"
  if [[ -z "${image_path}" ]]; then
    if ((require_images)); then bad "Не найден образ ${filename}."; else note "Пока не найден образ ${filename}."; fi
    return
  fi
  ok "Найден образ: ${image_path}"
  for md5_path in "${image_path}.md5" "${image_path%.*}.md5"; do
    if [[ -f "${md5_path}" ]]; then
      ok "Найдена контрольная сумма: ${md5_path}"
      return
    fi
  done
  if ((require_images)); then bad "Для ${filename} нет соседнего .md5."; else note "Для ${filename} нет соседнего .md5."; fi
}

section 'Образы лабораторного стенда'
check_image_with_md5 "${ROUTER_IMAGE}"
if [[ "${profile}" == 'dynamips' ]]; then
  if find_image "${SWITCH_IMAGE}"; then
    check_image_with_md5 "${SWITCH_IMAGE}"
  else
    note "Основной образ ${SWITCH_IMAGE} не найден; проверяю резервный."
    check_image_with_md5 "${FALLBACK_SWITCH_IMAGE}"
  fi
elif find_image "${IOSVL2_IMAGE}.part01"; then
  ok 'Обнаружен комплект частей IOSvL2. Мастер соберёт образ на этапе импорта.'
else
  check_image_with_md5 "${IOSVL2_IMAGE}"
fi

section 'Результат'
printf 'Ошибок: %d; предупреждений: %d\n' "${failures}" "${warnings}"
((failures == 0))
