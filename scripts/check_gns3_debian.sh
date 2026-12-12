#!/usr/bin/env bash
set -uo pipefail

# Read-only readiness check for a Debian 12/13 amd64 GNS3 workstation.

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
project_root="$(cd -- "${script_dir}/.." && pwd -P)"
# shellcheck source=lib/common.sh
source "${script_dir}/lib/common.sh"
# shellcheck source=../config/lab.conf
source "${project_root}/config/lab.conf"
export PATH="${HOME}/.local/bin:/usr/local/bin:/usr/sbin:/sbin:${PATH}"

failures=0
warnings=0
dynamips_only=0
images_dir='/opt/gns3/images'

usage() {
  cat <<'EOF'
Использование:
  ./check_gns3_debian.sh [--dynamips-only] [--images-dir DIR]

--dynamips-only  Проверить профиль Legacy, который использует только Dynamips.
--images-dir DIR  Каталог установленных образов. По умолчанию: /opt/gns3/images.
EOF
}

while (($#)); do
  case "$1" in
    --dynamips-only)
      dynamips_only=1
      ;;
    --images-dir)
      (($# >= 2)) || { printf '[ERROR] После --images-dir укажите путь\n' >&2; exit 2; }
      images_dir="$2"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf '[ERROR] Неизвестный параметр: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

pass() {
  printf '[PASS] %s\n' "$*"
}

warn() {
  printf '[WARN] %s\n' "$*"
  warnings=$((warnings + 1))
}

fail() {
  printf '[FAIL] %s\n' "$*"
  failures=$((failures + 1))
}

check_command() {
  if command -v "$1" >/dev/null 2>&1; then
    pass "$1: $(command -v "$1")"
  else
    fail "$1 не найдена в PATH"
  fi
}

printf '%s\n' '=== Ресурсы станции ==='
if ((EUID == 0)); then
  fail 'Запустите проверку от пользователя GNS3 без sudo'
fi
cpu_count="$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '0')"
ram_mib="$(awk '/MemTotal:/ {printf "%d", $2 / 1024}' /proc/meminfo 2>/dev/null || printf '0')"
disk_kib="$(df -Pk / 2>/dev/null | awk 'NR==2 {print $4}')"
disk_gib="$((disk_kib / 1024 / 1024))"

printf 'Потоки процессора: %s\nRAM: %s MiB\nСвободно на /: %s GiB\n' \
  "${cpu_count}" "${ram_mib}" "${disk_gib}"

((cpu_count >= 8)) && pass 'Доступно не менее 8 потоков процессора' \
  || fail 'Требуется не менее 8 потоков процессора'
((ram_mib >= 15000)) && pass 'ОЗУ соответствует требованию 16 ГБ' \
  || fail 'Требуется 16 ГБ оперативной памяти'

if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  source /etc/os-release
  if [[ "${ID:-}" == 'debian' && ( "${VERSION_ID:-}" == '12' || "${VERSION_ID:-}" == '13' ) ]]; then
    pass "Операционная система: ${PRETTY_NAME:-Debian}"
  else
    fail "Требуется Debian 12 или 13, обнаружена ${PRETTY_NAME:-unknown}"
  fi
else
  fail 'Не удалось прочитать /etc/os-release'
fi

if [[ "$(uname -m 2>/dev/null || true)" == 'x86_64' && "$(dpkg --print-architecture 2>/dev/null || true)" == 'amd64' ]]; then
  pass 'Архитектура Debian amd64 / x86_64'
else
  fail 'Требуется архитектура Debian amd64 / x86_64'
fi

if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
  pass 'systemd запущен'
else
  fail 'Загрузите станцию с systemd'
fi
if command -v systemd-detect-virt >/dev/null 2>&1 \
    && systemd-detect-virt --quiet --container; then
  fail 'Для стенда нужна рабочая станция или полноценная ВМ с Debian'
fi

if ((dynamips_only)); then
  pass 'Выбран профиль Legacy. Для него KVM и libvirt не требуются'
else
  if grep -Eq '(vmx|svm)' /proc/cpuinfo 2>/dev/null; then
    pass 'Процессор предоставляет VT-x/AMD-V'
  else
    fail 'Не видны флаги VT-x/AMD-V. Проверьте BIOS/UEFI и настройки виртуализации ВМ'
  fi

  if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    pass 'Пользователь имеет доступ к /dev/kvm на чтение и запись'
  else
    fail 'Нет доступа к /dev/kvm. Проверьте группу kvm и войдите в сеанс заново'
  fi

  libvirt_active=0
  for libvirt_unit in libvirtd.service libvirtd.socket virtqemud.service virtqemud.socket; do
    if systemctl is-active --quiet "${libvirt_unit}" 2>/dev/null; then
      libvirt_active=1
      break
    fi
  done
  if ((libvirt_active)); then
    pass 'Служба или сокет libvirt для QEMU активны'
  else
    fail 'Службы и сокеты libvirtd и virtqemud не активны'
  fi
fi

printf '%s\n' '=== Установленные программы ==='
executables=(gns3 gns3server dynamips ubridge vpcs telnet xterm pipx getcap setcap)
((dynamips_only)) || executables+=(virsh)
for executable in "${executables[@]}"; do
  check_command "${executable}"
done

if command -v wireshark >/dev/null 2>&1; then
  pass "Wireshark: $(command -v wireshark)"
else
  warn 'Wireshark не установлен. Для просмотра захвата трафика выберите его в мастере'
fi

if ((!dynamips_only)); then
  if command -v qemu-system-x86_64 >/dev/null 2>&1; then
    pass "QEMU: $(command -v qemu-system-x86_64)"
  else
    fail 'Не найдена команда qemu-system-x86_64. Установите пакет qemu-system-x86'
  fi
  check_command qemu-img
  if command -v virsh >/dev/null 2>&1; then
    if timeout 10 virsh -c qemu:///system list --all >/dev/null 2>&1; then
      pass 'Пользователь может подключиться к qemu:///system'
    else
      fail 'Нет подключения к qemu:///system. Проверьте службы libvirt и группы, войдите в сеанс заново'
    fi
  fi
fi

printf '%s\n' '=== Пакеты Python и Qt ==='
for package_name in pipx python3-venv python3-pyqt6 python3-pyqt6.qtsvg python3-pyqt6.qtwebsockets libcap2-bin; do
  if dpkg-query -W -f='${Status}\n' "${package_name}" 2>/dev/null | grep -Fxq 'install ok installed'; then
    pass "Пакет Debian установлен: ${package_name}"
  else
    fail "Отсутствует обязательный пакет Debian: ${package_name}"
  fi
done

if command -v gns3 >/dev/null 2>&1; then
  gns3_shebang=''
  IFS= read -r gns3_shebang < "$(command -v gns3)" || true
  gns3_python="${gns3_shebang#\#!}"
  if [[ "${gns3_shebang}" == '#!'* && -x "${gns3_python}" ]]; then
    if timeout 10 "${gns3_python}" -c '
from PyQt6 import QtCore, QtWidgets, QtSvg, QtSvgWidgets, QtWebSockets
print("PyQt6 " + QtCore.PYQT_VERSION_STR + ": QtWidgets, QtSvg, QtSvgWidgets, QtWebSockets available")
'; then
      pass 'Интерпретатор GNS3 GUI загрузил необходимые модули PyQt6'
    else
      fail 'GNS3 GUI не загрузил PyQt6. Проверьте окружение pipx и параметр --system-site-packages'
    fi
  else
    fail 'Не удалось найти интерпретатор для GNS3 GUI из окружения pipx'
  fi
fi

printf '%s\n' '=== Версии ==='
if command -v gns3 >/dev/null 2>&1; then
  gns3_gui_version="$(QT_QPA_PLATFORM=offscreen timeout 10 gns3 --version 2>&1 || true)"
  [[ "${gns3_gui_version}" == *"${GNS3_VERSION}"* ]] \
    && pass "GNS3 GUI ${GNS3_VERSION}" \
    || fail "Неожиданная версия GNS3 GUI: ${gns3_gui_version:-unavailable}"
fi
if command -v gns3server >/dev/null 2>&1; then
  gns3_server_version="$(timeout 10 gns3server --version 2>&1 | head -n 1 || true)"
  [[ "${gns3_server_version}" == *"${GNS3_VERSION}"* ]] \
    && pass "GNS3 Server ${GNS3_VERSION}" \
    || fail "Неожиданная версия GNS3 Server: ${gns3_server_version:-unavailable}"
fi
if command -v dynamips >/dev/null 2>&1; then
  dynamips_output="$(timeout 10 dynamips -P none 2>&1 || true)"
  dynamips_detected_version="$(extract_dynamips_version "${dynamips_output}")"
  [[ "${dynamips_detected_version}" == "${DYNAMIPS_VERSION}" ]] \
    && pass "Dynamips ${DYNAMIPS_VERSION}" \
    || fail "Неожиданная версия Dynamips: ${dynamips_detected_version:-unavailable}"
fi
if command -v ubridge >/dev/null 2>&1; then
  ubridge_output="$(timeout 10 ubridge -v 2>&1 | head -n 1 || true)"
  [[ "${ubridge_output}" == *"${UBRIDGE_VERSION}"* ]] \
    && pass "uBridge ${UBRIDGE_VERSION}" \
    || fail "Неожиданная версия uBridge: ${ubridge_output:-unavailable}"
fi
if command -v vpcs >/dev/null 2>&1; then
  vpcs_output="$(timeout 10 vpcs -v 2>&1 | head -n 2 || true)"
  [[ "${vpcs_output}" == *"${VPCS_VERSION}"* || "${vpcs_output}" == *'version 0.8'* || "${vpcs_output}" == *'Ver 0.8'* ]] \
    && pass "VPCS ${VPCS_VERSION}" \
    || fail "Неожиданная версия VPCS: ${vpcs_output:-unavailable}"
fi

printf '%s\n' '=== Права uBridge ==='
if command -v ubridge >/dev/null 2>&1; then
  ubridge_path="$(command -v ubridge)"
  capabilities="$(getcap "${ubridge_path}" 2>/dev/null || true)"
  if [[ "${capabilities}" == *cap_net_admin* && "${capabilities}" == *cap_net_raw* ]]; then
    pass "${capabilities}"
  else
    fail 'Проверьте права cap_net_admin и cap_net_raw у uBridge'
  fi
fi

printf '%s\n' '=== Каталоги образов ==='

can_read_path() {
  local path="$1"
  [[ -r "${path}" ]] && return 0
  command -v sudo >/dev/null 2>&1 && sudo test -r "${path}"
}

can_access_directory() {
  local path="$1"
  if [[ -d "${path}" && -r "${path}" && -x "${path}" ]]; then
    return 0
  fi
  command -v sudo >/dev/null 2>&1 \
    && sudo test -d "${path}" \
    && sudo test -r "${path}" \
    && sudo test -x "${path}"
}

image_dirs=("${images_dir}/IOS")
((dynamips_only)) || image_dirs+=("${images_dir}/QEMU")
for image_dir in "${image_dirs[@]}"; do
  if can_access_directory "${image_dir}"; then
    pass "Каталог образов доступен: ${image_dir}"
  else
    fail "Каталог отсутствует или недоступен: ${image_dir}"
  fi
done

if can_read_path "${images_dir}/SHA256SUMS"; then
  pass 'Файл контрольных сумм SHA256SUMS найден'
  if [[ -r "${images_dir}/SHA256SUMS" ]]; then
    (
      cd "${images_dir}" || exit 1
      sed 's#  /opt/gns3/images/#  #' SHA256SUMS | sha256sum -c -
    ) || fail 'Контрольная сумма образа не совпала. Повторите импорт образов'
  else
    sudo sha256sum -c "${images_dir}/SHA256SUMS" \
      || fail 'Контрольная сумма образа не совпала. Повторите импорт образов'
  fi
else
  warn 'Файл SHA256SUMS отсутствует. Повторите импорт образов через мастер'
fi

expected_router="${ROUTER_IMAGE%.bin}.image"
if can_read_path "${images_dir}/IOS/${expected_router}" \
  || can_read_path "${images_dir}/IOS/${ROUTER_IMAGE}"; then
  pass "Образ маршрутизатора установлен: ${ROUTER_IMAGE}"
else
  fail "Не найден образ маршрутизатора: ${ROUTER_IMAGE}"
fi

if ((dynamips_only)); then
  expected_switch="${SWITCH_IMAGE%.bin}.image"
  fallback_switch="${FALLBACK_SWITCH_IMAGE%.bin}.image"
  if can_read_path "${images_dir}/IOS/${expected_switch}" \
    || can_read_path "${images_dir}/IOS/${SWITCH_IMAGE}"; then
    pass "Образ EtherSwitch установлен: ${SWITCH_IMAGE}"
  elif can_read_path "${images_dir}/IOS/${fallback_switch}" \
    || can_read_path "${images_dir}/IOS/${FALLBACK_SWITCH_IMAGE}"; then
    warn "Установлен резервный образ EtherSwitch: ${FALLBACK_SWITCH_IMAGE}"
  else
    fail "Не найден подходящий образ EtherSwitch"
  fi
else
  can_read_path "${images_dir}/QEMU/${IOSVL2_IMAGE}" \
    && pass "Образ IOSvL2 установлен: ${IOSVL2_IMAGE}" \
    || fail "Не найден образ IOSvL2: ${IOSVL2_IMAGE}"
fi

printf '%s\n' '=== Группы пользователя и доступ к серверу ==='
active_groups="$(id -nG 2>/dev/null || true)"
[[ " ${active_groups} " == *' gns3lab '* ]] \
  && pass 'Группа gns3lab действует в текущем сеансе' \
  || fail 'Группа gns3lab ещё не действует. Выйдите из сеанса и войдите снова'

if ((!dynamips_only)); then
  for required_group in libvirt kvm; do
    [[ " $(id -nG 2>/dev/null || true) " == *" ${required_group} "* ]] \
      && pass "В текущем сеансе действует группа ${required_group}" \
      || fail "В текущем сеансе отсутствует группа ${required_group}"
  done
fi

if command -v ss >/dev/null 2>&1; then
  if ss -ltn 2>/dev/null | awk '$4 ~ /(^|:)3080$/ {print $4}' \
      | grep -Eq '^(0\.0\.0\.0:3080|\[::\]:3080|\*:3080)$'; then
    fail 'GNS3 слушает порт 3080 на всех интерфейсах. Укажите адрес 127.0.0.1'
  elif ss -ltn 2>/dev/null | awk '$4 ~ /(^|:)3080$/ {print $4}' | grep -q .; then
    pass 'Порт 3080 не открыт на всех интерфейсах'
  else
    warn 'Сейчас GNS3 Server не слушает порт 3080'
  fi
fi

gns3_config_file="${HOME}/.config/GNS3/2.2/gns3_server.conf"
if [[ -r "${gns3_config_file}" ]]; then
  if awk '
    /^\[Server\][[:space:]]*$/ {in_server=1; next}
    /^\[/ {in_server=0}
    in_server && $0 ~ /^[[:space:]]*host[[:space:]]*=[[:space:]]*127\.0\.0\.1[[:space:]]*$/ {found=1}
    END {exit !found}
  ' "${gns3_config_file}"; then
    pass 'GNS3 Server настроен на 127.0.0.1'
  else
    fail "Адрес GNS3 Server отличается от 127.0.0.1 в ${gns3_config_file}"
  fi
else
  fail "Не найден файл настроек GNS3 Server: ${gns3_config_file}"
fi

printf '%s\n' '=== API GNS3 Server и зарегистрированные шаблоны ==='
if command -v gns3server >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  template_profile='full'
  ((dynamips_only)) && template_profile='dynamips'
  if python3 "${script_dir}/register_appliances.py" \
      --profile "${template_profile}" --expected-version "${GNS3_VERSION}" --check; then
    pass 'Локальный API и три шаблона SSA10 готовы'
  else
    fail "Не удалось проверить API или шаблоны. Выполните bash setup.sh --profile ${template_profile} --templates"
  fi
else
  fail 'Для проверки API нужны gns3server и python3'
fi

printf '%s\n' '=== Итог ==='
printf 'Ошибок: %d\nПредупреждений: %d\n' "${failures}" "${warnings}"

((failures == 0))
