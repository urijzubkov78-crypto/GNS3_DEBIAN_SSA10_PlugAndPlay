#!/usr/bin/env bash
set -Eeuo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib/logging.sh
source "${script_dir}/lib/logging.sh"
log_child_traps

# Installs locally supplied, licensed images into /opt/gns3/images.
# It intentionally does not automate authenticated Cisco downloads.

allow_unknown=0
dry_run=0
images_root="${GNS3_IMAGES_ROOT:-/opt/gns3/images}"
use_sudo=1
[[ "${images_root}" == '/opt/gns3/images' ]] || use_sudo=0

declare -A known_md5=(
  ['c2691-entservicesk9-mz.124-13b.bin']='c03ea442cd0306149821ec58b9aa667d'
  ['c3660-ik9o3s-mz.124-13b.bin']='f0c802383f98bc081eaaed3bb7ced05c'
  ['c3725-adventerprisek9-mz.124-15.T14.bin']='42baf17af10d9a1471bf542f0bfd07c7'
  ['c3725-adventerprisek9-mz.124-15.T14.image']='64f8c427ed48fd21bd02cf1ff254c4eb'
  ['c3745-adventerprisek9-mz.124-25d.bin']='563797308a3036337c3dee9b4ab54649'
  ['c3745-adventerprisek9-mz.124-25d.image']='ddbaf74274822b50fa9670e10c75b08f'
  ['vios_l2-adventerprisek9-m.ssa.high_iron_20200929.qcow2']='99ecab32de12410c533e6abd4e9710aa'
  ['vios_l2-adventerprisek9-m.ssa.high_iron_20190423.qcow2']='71cacb678f98a106f99e889b97b34686'
)

declare -A converted_name=(
  ['c2691-entservicesk9-mz.124-13b.bin']='c2691-entservicesk9-mz.124-13b.image'
  ['c3660-ik9o3s-mz.124-13b.bin']='c3660-ik9o3s-mz.124-13b.image'
  ['c3725-adventerprisek9-mz.124-15.T14.bin']='c3725-adventerprisek9-mz.124-15.T14.image'
  ['c3745-adventerprisek9-mz.124-25d.bin']='c3745-adventerprisek9-mz.124-25d.image'
)

declare -A converted_md5=(
  ['c2691-entservicesk9-mz.124-13b.bin']='306402b874eb783036d6c7c64a100e59'
  ['c3660-ik9o3s-mz.124-13b.bin']='51a9642adaa6dfee05621e3e2e813dab'
  ['c3725-adventerprisek9-mz.124-15.T14.bin']='64f8c427ed48fd21bd02cf1ff254c4eb'
  ['c3745-adventerprisek9-mz.124-25d.bin']='ddbaf74274822b50fa9670e10c75b08f'
)

usage() {
  cat <<'EOF'
Использование:
  ./install_gns3_images.sh [--dry-run] [--allow-unknown] IMAGE [IMAGE ...]

Примеры:
  ./install_gns3_images.sh /mnt/media/c3725-...image /mnt/media/vios_l2-...qcow2
  ./install_gns3_images.sh /mnt/repo/ios-2691/c2691-...bin /mnt/repo/ios-3660/c3660-...bin

Для импорта требуется совпадение контрольной суммы.
Для дополнительного образа поместите рядом файл IMAGE.md5 или BASENAME.md5
с его контрольной суммой MD5.
--dry-run проверяет и распаковывает образы во временной папке.
--allow-unknown разрешает дополнительный образ без известной контрольной суммы.
EOF
}

die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

as_admin() {
  if ((use_sudo)); then
    sudo "$@"
  else
    "$@"
  fi
}

files=()
while (($#)); do
  case "$1" in
    --allow-unknown)
      allow_unknown=1
      ;;
    --dry-run)
      dry_run=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      files+=("$1")
      ;;
  esac
  shift
done

((${#files[@]} > 0)) || die 'Укажите хотя бы один файл образа.'
if ((!dry_run && use_sudo)); then
  command -v sudo >/dev/null 2>&1 || die 'Для установки нужен sudo.'
fi
command -v md5sum >/dev/null 2>&1 || die 'Не найдена команда md5sum.'
command -v sha256sum >/dev/null 2>&1 || die 'Не найдена команда sha256sum.'
command -v unzip >/dev/null 2>&1 || die 'Для распаковки файлов Cisco IOS .bin нужен unzip.'

work_dir="$(mktemp -d -t gns3-images.XXXXXX)"
pending_file=''
cleanup() {
  if [[ -n "${pending_file}" ]]; then as_admin rm -f -- "${pending_file}"; fi
  rm -rf -- "${work_dir}"
}
trap cleanup EXIT

# Copy next to the target so a failed copy cannot truncate a working image.
publish_file() {
  local source="$1" target="$2" mode_args=(-m 0640)
  ((use_sudo)) && mode_args+=(-o root -g gns3lab)
  pending_file="$(as_admin mktemp -- "${target}.installing.XXXXXX")"
  as_admin install "${mode_args[@]}" -- "${source}" "${pending_file}"
  as_admin cmp -s -- "${source}" "${pending_file}" || die "Ошибка проверки копии ${target}."
  as_admin mv -fT -- "${pending_file}" "${target}"
  pending_file=''
}

if ((!dry_run)); then
  if ((use_sudo)); then
    sudo groupadd -f gns3lab
    sudo install -d -o root -g gns3lab -m 2750 "${images_root}/IOS"
    sudo install -d -o root -g gns3lab -m 2750 "${images_root}/QEMU"
  else
    mkdir -p -- "${images_root}/IOS" "${images_root}/QEMU"
    chmod 0750 "${images_root}/IOS" "${images_root}/QEMU" 2>/dev/null || true
  fi
fi

for source_file in "${files[@]}"; do
  [[ -f "${source_file}" ]] || die "Не найден файл: ${source_file}"
  base_name="$(basename -- "${source_file}")"
  actual_md5="$(md5sum -- "${source_file}" | awk '{print $1}')"
  registry_md5="${known_md5[${base_name}]:-}"
  sidecar_md5=''
  sidecar_file=''

  for candidate in "${source_file}.md5" "${source_file%.*}.md5"; do
    if [[ -f "${candidate}" ]]; then
      sidecar_file="${candidate}"
      sidecar_text="$(tr '[:upper:]' '[:lower:]' < "${candidate}")"
      if [[ "${sidecar_text}" =~ ([0-9a-f]{32}) ]]; then
        sidecar_md5="${BASH_REMATCH[1]}"
      else
        die "Не найдена корректная контрольная сумма MD5 в ${candidate}"
      fi
      break
    fi
  done

  if [[ -n "${registry_md5}" && -n "${sidecar_md5}" && "${registry_md5}" != "${sidecar_md5}" ]]; then
    die "Контрольная сумма из файла для ${base_name} расходится с контрольной суммой из реестра GNS3"
  fi

  expected_md5="${registry_md5:-${sidecar_md5}}"

  if [[ -n "${expected_md5}" ]]; then
    [[ "${actual_md5}" == "${expected_md5}" ]] \
      || die "Не совпала MD5 для ${base_name}: ожидается ${expected_md5}, получена ${actual_md5}"
    if [[ -n "${sidecar_file}" ]]; then
      printf '[OK] MD5 совпала с указанной в %s\n' "${sidecar_file}"
    else
      printf '[OK] MD5 совпала с контрольной суммой из реестра GNS3\n'
    fi
  elif ((allow_unknown)); then
    printf '[WARN] Устанавливаю дополнительный образ без известной контрольной суммы: %s\n' "${base_name}" >&2
  else
    die "Неизвестный образ '${base_name}'. Поместите рядом файл .md5 с его контрольной суммой."
  fi

  install_source="${source_file}"
  install_name="${base_name}"

  if [[ -n "${converted_name[${base_name}]:-}" ]]; then
    install_name="${converted_name[${base_name}]}"
    install_source="${work_dir}/${install_name}"
    # Info-ZIP returns 1 for the ELF prefix of a self-extracting IOS.
    # Only accept a warning if the extracted bytes pass the pinned digest below.
    unzip_code=0
    unzip -p "${source_file}" > "${install_source}" || unzip_code=$?
    ((unzip_code <= 1)) || die "Не удалось распаковать ${base_name} (код unzip: ${unzip_code})."
    unpacked_md5="$(md5sum -- "${install_source}" | awk '{print $1}')"
    [[ "${unpacked_md5}" == "${converted_md5[${base_name}]}" ]] \
      || die "Не совпала MD5 после распаковки ${base_name}: ожидается ${converted_md5[${base_name}]}, получена ${unpacked_md5}"
    printf '[OK] Образ %s распакован в %s\n' "${base_name}" "${install_name}"
  elif [[ "${base_name}" == *.bin ]] && unzip -tqq "${source_file}" >/dev/null 2>&1; then
    install_name="${base_name%.bin}.image"
    install_source="${work_dir}/${install_name}"
    unzip -p "${source_file}" > "${install_source}"
    unpacked_md5="$(md5sum -- "${install_source}" | awk '{print $1}')"
    printf '[OK] Образ %s распакован в %s (MD5 %s)\n' \
      "${base_name}" "${install_name}" "${unpacked_md5}"
  fi

  case "${install_name}" in
    *.qcow2)
      destination_dir="${images_root}/QEMU"
      ;;
    *.image|*.bin)
      destination_dir="${images_root}/IOS"
      ;;
    *)
      die "Неподдерживаемое расширение файла: ${install_name}"
      ;;
  esac

  if ((dry_run)); then
    printf '[DRY-RUN] %s -> %s/%s\n' \
      "${source_file}" "${destination_dir}" "${install_name}"
    continue
  fi

  destination_path="${destination_dir}/${install_name}"
  [[ -s "${install_source}" ]] || die "Пустой образ: ${install_source}"
  publish_file "${install_source}" "${destination_path}"

  printf '[OK] Образ установлен и проверен: %s\n' "${destination_path}"
  as_admin sha256sum "${destination_path}"
done

if ((dry_run)); then
  printf '[OK] Проверка образов завершена.\n'
  exit 0
fi

manifest_tmp="${work_dir}/SHA256SUMS"

as_admin find "${images_root}/IOS" "${images_root}/QEMU" -maxdepth 1 -type f ! -name '*.installing.*' -print0 \
  > "${work_dir}/installed.list"
while IFS= read -r -d '' image_file; do
  as_admin sha256sum "${image_file}"
done < "${work_dir}/installed.list" > "${manifest_tmp}"

[[ -s "${manifest_tmp}" ]] || die 'Список установленных образов пуст.'
publish_file "${manifest_tmp}" "${images_root}/SHA256SUMS"

as_admin test -s "${images_root}/SHA256SUMS" \
  || die "Не удалось создать файл контрольных сумм: ${images_root}/SHA256SUMS"
printf '[OK] Файл контрольных сумм: %s/SHA256SUMS\n' "${images_root}"
printf '[INFO] Каталог установленных образов IOS: %s/IOS\n' "${images_root}"
printf '[INFO] Каталог установленных образов QEMU: %s/QEMU\n' "${images_root}"
