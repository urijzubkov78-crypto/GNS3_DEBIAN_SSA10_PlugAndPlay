#!/usr/bin/env bash
set -Eeuo pipefail

# Debian 12/13 amd64 workstation installer. Run as the desktop user with sudo.
# Python applications stay in pipx environments; apt owns Python and Qt.

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
project_root="$(cd -- "${script_dir}/.." && pwd -P)"
# shellcheck source=../config/lab.conf
source "${project_root}/config/lab.conf"
# shellcheck source=lib/logging.sh
source "${script_dir}/lib/logging.sh"
log_child_traps

readonly GNS3_VERSION="${GNS3_VERSION:-2.2.61}"
readonly DYNAMIPS_VERSION="${DYNAMIPS_VERSION:-0.2.25}"
readonly UBRIDGE_VERSION="${UBRIDGE_VERSION:-1.2.0}"
readonly VPCS_VERSION="${VPCS_VERSION:-0.8.4}"
readonly SYSTEM_PYTHON='/usr/bin/python3'

export PATH="${HOME}/.local/bin:/usr/local/bin:/usr/sbin:/sbin:${PATH}"

full_update=0
profile="${DEFAULT_PROFILE:-full}"
install_wireshark=1
install_virt_tools=1
install_extra_tools=1

usage() {
  cat <<'EOF'
Запуск: ./install_gns3_debian.sh [--profile dynamips|full] [параметры]

Требуется рабочая станция Debian 12 Bookworm или Debian 13 Trixie, amd64, с systemd.
Запускайте от обычного пользователя GNS3 с правом sudo.

  --profile          dynamips: c2691/c3660; full: c2691 и IOSvL2 через QEMU/KVM.
  --full-update      Обновить установленные пакеты Debian.
  --skip-wireshark   Пропустить Wireshark и настройку захвата пакетов.
  --skip-virt-tools  Пропустить virt-manager, virtinst, OVMF и ssh-askpass.
  --skip-extra-tools Пропустить mtools.
  --minimal         Установить только обязательные компоненты профиля.
  -h, --help        Показать справку.

В мастере setup.sh эти компоненты выбираются пробелом.
Версии можно задать переменными GNS3_VERSION, DYNAMIPS_VERSION, UBRIDGE_VERSION, VPCS_VERSION.
EOF
}

log() {
  export GNS3_STAGE="$*"
  printf '[INFO] %s\n' "$*"
}

warn() { printf '[WARN] %s\n' "$*" >&2; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

while (($#)); do
  case "$1" in
    --profile)
      (($# >= 2)) || die 'Укажите значение после --profile.'
      profile="$2"
      shift
      ;;
    --full-update) full_update=1 ;;
    --skip-wireshark) install_wireshark=0 ;;
    --skip-virt-tools) install_virt_tools=0 ;;
    --skip-extra-tools) install_extra_tools=0 ;;
    --minimal)
      install_wireshark=0
      install_virt_tools=0
      install_extra_tools=0
      ;;
    -h|--help) usage; exit 0 ;;
    *) die "Неизвестный параметр: $1" ;;
  esac
  shift
done

case "${profile}" in
  dynamips|full) ;;
  *) die "Неизвестный профиль '${profile}'. Выберите dynamips или full." ;;
esac
[[ "${profile}" == 'full' ]] || install_virt_tools=0

[[ ${EUID} -ne 0 ]] || die 'Откройте терминал обычного пользователя и запустите скрипт без sudo перед командой.'
command -v sudo >/dev/null 2>&1 || die 'Пользователю нужен установленный и настроенный sudo.'
command -v apt-get >/dev/null 2>&1 || die 'Не найден apt-get. Требуется Debian 12 или 13.'
command -v dpkg >/dev/null 2>&1 || die 'Не найден dpkg.'
[[ -r /etc/os-release ]] || die 'Не найден /etc/os-release.'
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == 'debian' ]] || die 'Для установки требуется Debian 12 или 13.'
case "${VERSION_ID:-}:${VERSION_CODENAME:-}" in
  12:bookworm|13:trixie) ;;
  *) die "Неподдерживаемая версия Debian: ${VERSION_ID:-unknown}/${VERSION_CODENAME:-unknown}." ;;
esac
[[ "$(dpkg --print-architecture)" == 'amd64' ]] || die 'Требуется Debian для amd64.'
command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]] \
  || die 'Загрузите рабочую станцию Debian с systemd.'
if command -v systemd-detect-virt >/dev/null 2>&1 \
    && systemd-detect-virt --quiet --container; then
  die 'Запустите мастер на станции Debian или в полноценной виртуальной машине с systemd.'
fi
workstation_user="$(id -un)"
readonly workstation_user

apt_install() {
  sudo env DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 install -y --no-install-recommends "$@"
}

log "Debian ${VERSION_ID} ${VERSION_CODENAME}; profile=${profile}; wireshark=${install_wireshark}; virt_tools=${install_virt_tools}; extra_tools=${install_extra_tools}."
# sudo -v can prompt even when commands are allowed without a password.
sudo true || die 'Не удалось выполнить команду через sudo. Проверьте права пользователя и повторите запуск из терминала.'

log 'Обновляю индекс APT и проверяю обязательные пакеты.'
sudo apt-get -o Acquire::Retries=5 -o APT::Update::Error-Mode=any update \
  || die 'Не удалось обновить индекс APT. Проверьте сеть и источники пакетов Debian, затем повторите установку.'
# shellcheck source=lib/debian_packages.sh
source "${script_dir}/lib/debian_packages.sh"
required_packages=("${base_packages[@]}")
[[ "${profile}" == 'full' ]] && required_packages+=("${full_packages[@]}")
apt-get --simulate --no-install-recommends install "${required_packages[@]}" \
  || die 'APT не может установить обязательные пакеты. Названия и причина указаны выше в журнале.'
if ((full_update)); then
  log 'Обновляю установленные пакеты Debian.'
  sudo env DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 upgrade -y
fi

log 'Устанавливаю обязательные пакеты выбранного профиля.'
apt_install "${required_packages[@]}"

"${SYSTEM_PYTHON}" -c 'import sys; assert sys.version_info >= (3, 9)' \
  || die 'Для GNS3 нужен Python версии 3.9 или новее.'
"${SYSTEM_PYTHON}" -c 'from PyQt6 import QtCore, QtGui, QtNetwork, QtWidgets, QtSvg, QtSvgWidgets, QtWebSockets; print("System Qt:", QtCore.QT_VERSION_STR)' \
  || die 'Не удалось загрузить необходимые модули PyQt6 из пакетов Debian.'

if [[ "${profile}" == 'full' ]]; then
  if ((install_virt_tools)); then
    log 'Устанавливаю средства управления виртуализацией.'
    apt_install "${virt_tool_packages[@]}" \
      || warn 'Не удалось установить часть рекомендуемых средств виртуализации.'
  fi

  log 'Запускаю системную службу libvirt.'
  libvirt_unit=''
  for candidate_unit in libvirtd.socket virtqemud.socket libvirtd.service virtqemud.service; do
    if [[ "$(systemctl show --property=LoadState --value "${candidate_unit}" 2>/dev/null || true)" == 'loaded' ]]; then
      libvirt_unit="${candidate_unit}"
      break
    fi
  done
  [[ -n "${libvirt_unit}" ]] \
    || die 'После установки libvirt не найдены служба или сокет libvirtd/virtqemud.'
  sudo systemctl enable --now "${libvirt_unit}"
  sudo virsh --connect qemu:///system list --all >/dev/null \
    || die 'После запуска libvirt подключение к qemu:///system не удалось.'
  for group_name in libvirt kvm; do
    getent group "${group_name}" >/dev/null \
      || die "Обязательная группа '${group_name}' не создана при установке пакетов Debian."
    sudo usermod -aG "${group_name}" "${workstation_user}"
  done
fi

if ((install_extra_tools)); then
  log 'Устанавливаю дополнительные утилиты.'
  apt_install mtools || warn 'Не удалось установить дополнительный пакет mtools.'
fi

if ((install_wireshark)); then
  log 'Устанавливаю Wireshark и настраиваю права на захват пакетов.'
  printf '%s\n' 'wireshark-common wireshark-common/install-setuid boolean false' \
    | sudo debconf-set-selections
  if apt_install wireshark wireshark-common; then
    dumpcap_path="$(command -v dumpcap || true)"
    [[ -n "${dumpcap_path}" && -f "${dumpcap_path}" ]] \
      || die 'После установки Wireshark не найден dumpcap.'
    sudo groupadd --system -f wireshark
    sudo chown root:wireshark "${dumpcap_path}"
    sudo chmod 0750 "${dumpcap_path}"
    sudo setcap cap_net_admin,cap_net_raw=eip "${dumpcap_path}"
    sudo usermod -aG wireshark "${workstation_user}"
    log 'Захват пакетов через dumpcap разрешён группе wireshark.'
  else
    warn 'Не удалось установить Wireshark. Захват пакетов через него будет недоступен.'
  fi
fi

log "Устанавливаю GNS3 GUI и Server ${GNS3_VERSION} в окружения pipx пользователя."
"${SYSTEM_PYTHON}" -m pipx ensurepath
"${SYSTEM_PYTHON}" -m pipx install --force --python "${SYSTEM_PYTHON}" "gns3-server==${GNS3_VERSION}"
"${SYSTEM_PYTHON}" -m pipx install --force --python "${SYSTEM_PYTHON}" \
  --system-site-packages "gns3-gui==${GNS3_VERSION}"
"${SYSTEM_PYTHON}" -m pipx inject --force gns3-gui "gns3-server==${GNS3_VERSION}"
"${SYSTEM_PYTHON}" -m pipx runpip gns3-server check
# PyQt6 comes from Debian, so pip also sees unrelated system packages.
# Check the GUI venv directly to distinguish a single Debian metadata issue
# from any other pip error, without parsing pipx's wrapper diagnostics.
gui_entry="$(readlink -f -- "$(command -v gns3)")"
gui_python="${gui_entry%/*}/python"
[[ -x "${gui_python}" ]] || die 'Не найден Python из окружения GNS3 GUI.'
if gui_report="$("${gui_python}" -m pip check)"; then
  printf '%s\n' "${gui_report}"
else
  gui_code=$?
  debconf_notice='^apt-listchanges [0-9][0-9.+~-]* requires debconf, which is not installed\.$'
  if [[ "${VERSION_ID}" == 13 && "${gui_code}" == 1 && "${gui_report}" =~ ${debconf_notice} ]] \
      && [[ "$(dpkg-query -W -f='${Status}' debconf 2>/dev/null)" == 'install ok installed' ]] \
      && "${gui_python}" -c 'import debconf'; then
    log 'Debian 13: пакет debconf установлен и модуль доступен. pip не видит его метаданные для apt-listchanges.'
  else
    printf '%s\n' "${gui_report}" >&2
    die 'Не пройдена проверка зависимостей GNS3 GUI. Причина указана выше.'
  fi
fi
QT_QPA_PLATFORM=offscreen timeout 20 gns3 --version
timeout 20 gns3server --version

build_root="$(mktemp -d -t gns3-debian-build.XXXXXX)"
cleanup() {
  case "${build_root}" in
    */gns3-debian-build.*) rm -rf -- "${build_root}" ;;
  esac
}
trap cleanup EXIT

jobs="$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '4')"
((jobs > 8)) && jobs=8

log "Собираю Dynamips ${DYNAMIPS_VERSION}."
git clone --depth 1 --branch "v${DYNAMIPS_VERSION}" \
  https://github.com/GNS3/dynamips.git "${build_root}/dynamips"
cmake -S "${build_root}/dynamips" -B "${build_root}/dynamips/build" \
  -DDYNAMIPS_CODE=stable -DCMAKE_BUILD_TYPE=Release
cmake --build "${build_root}/dynamips/build" --parallel "${jobs}"
sudo cmake --install "${build_root}/dynamips/build"
sudo ldconfig

log "Собираю uBridge ${UBRIDGE_VERSION}."
git clone --depth 1 --branch "v${UBRIDGE_VERSION}" \
  https://github.com/GNS3/ubridge.git "${build_root}/ubridge"
make -C "${build_root}/ubridge" -j"${jobs}"
sudo make -C "${build_root}/ubridge" install
ubridge_path="$(command -v ubridge || true)"
[[ -n "${ubridge_path}" ]] || die 'После установки команда ubridge не найдена в PATH.'
sudo setcap cap_net_admin,cap_net_raw=ep "${ubridge_path}"

log "Собираю VPCS ${VPCS_VERSION}."
git clone --depth 1 --branch "v${VPCS_VERSION}" \
  https://github.com/GNS3/vpcs.git "${build_root}/vpcs"
(
  cd "${build_root}/vpcs/src"
  ./mk.sh 64
)
sudo install -m 0755 "${build_root}/vpcs/src/vpcs" /usr/local/bin/vpcs

log 'Готовлю каталоги образов и рабочую папку пользователя.'
sudo groupadd -f gns3lab
sudo usermod -aG gns3lab "${workstation_user}"
for image_directory in /opt/gns3 /opt/gns3/images /opt/gns3/images/IOS /opt/gns3/images/QEMU; do
  sudo install -d -o root -g gns3lab -m 2750 "${image_directory}"
done
install -d -m 0750 "${HOME}/GNS3/projects" "${HOME}/GNS3/appliances" "${HOME}/GNS3/configs"
home_images_link="${HOME}/GNS3/images"
if [[ -L "${home_images_link}" ]]; then
  current_link_target="$(readlink -- "${home_images_link}" || true)"
  if [[ "${current_link_target}" == '/opt/gns3/images' ]]; then
    log "Ссылка на образы уже существует: ${home_images_link} -> /opt/gns3/images"
  else
    warn "Сохраняю существующую ссылку ${home_images_link} -> ${current_link_target}."
  fi
elif [[ -e "${home_images_link}" ]]; then
  warn "Сохраняю ${home_images_link}. Образы находятся в /opt/gns3/images."
else
  ln -s /opt/gns3/images "${home_images_link}"
  log "Создана ссылка на образы: ${home_images_link} -> /opt/gns3/images"
fi

log 'Настраиваю локальный GNS3 Server на 127.0.0.1:3080.'
gns3_config_dir="${HOME}/.config/GNS3/2.2"
gns3_config_file="${gns3_config_dir}/gns3_server.conf"
install -d -m 0700 "${gns3_config_dir}"
if [[ -f "${gns3_config_file}" ]]; then
  cp -a -- "${gns3_config_file}" "${gns3_config_file}.backup.$(date +%Y%m%d-%H%M%S)"
fi
PROFILE_FOR_CONFIG="${profile}" GNS3_CONFIG_FILE="${gns3_config_file}" "${SYSTEM_PYTHON}" <<'PY'
import configparser
import os
import pathlib
import tempfile

path = pathlib.Path(os.environ["GNS3_CONFIG_FILE"])
profile = os.environ["PROFILE_FOR_CONFIG"]
config = configparser.ConfigParser(interpolation=None)
if path.exists():
    config.read(path, encoding="utf-8")
if not config.has_section("Server"):
    config.add_section("Server")
server = config["Server"]
server["host"] = "127.0.0.1"
server["port"] = "3080"
server["local"] = "True"
server["allow_remote_console"] = "False"
server["auth"] = "False"
server["images_path"] = "/opt/gns3/images"
for name in ("projects", "appliances", "configs"):
    server[name + "_path"] = str(pathlib.Path.home() / "GNS3" / name)
if not config.has_section("Qemu"):
    config.add_section("Qemu")
enabled = "True" if profile == "full" else "False"
config["Qemu"]["enable_hardware_acceleration"] = enabled
config["Qemu"]["require_hardware_acceleration"] = enabled
fd, temporary_name = tempfile.mkstemp(prefix="gns3-server-", dir=path.parent)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as stream:
        config.write(stream)
    os.chmod(temporary_name, 0o600)
    os.replace(temporary_name, path)
finally:
    if os.path.exists(temporary_name):
        os.unlink(temporary_name)
PY

state_file="${build_root}/versions.env"
printf '%s\n' \
  "PROFILE=${profile}" \
  "GNS3_VERSION=${GNS3_VERSION}" \
  "DYNAMIPS_VERSION=${DYNAMIPS_VERSION}" \
  "UBRIDGE_VERSION=${UBRIDGE_VERSION}" \
  "VPCS_VERSION=${VPCS_VERSION}" \
  "WIRESHARK_ENABLED=${install_wireshark}" \
  "VIRT_TOOLS_ENABLED=${install_virt_tools}" \
  "EXTRA_TOOLS_ENABLED=${install_extra_tools}" \
  "DEBIAN_VERSION=${VERSION_ID}" > "${state_file}"
sudo install -o root -g gns3lab -m 0640 "${state_file}" /opt/gns3/versions.env

log 'Версии компонентов и выбранные параметры:'
cat "${state_file}"
cat <<'EOF'

Программы установлены. По завершении мастера выйдите из сеанса и войдите снова,
чтобы применить права групп gns3lab, kvm, libvirt и wireshark выбранного профиля.
При полной установке мастер продолжит импорт образов и регистрацию устройств.
После входа выполните команду проверки, которую покажет мастер, и запустите GNS3.
EOF
