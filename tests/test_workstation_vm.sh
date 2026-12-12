#!/usr/bin/env bash
# Only for disposable GitHub-hosted CI. All installer commands run in the guest.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
release="${1:?}" version="${2:?}"
case "${release}:${version}" in bookworm:12|trixie:13) ;; *) exit 2 ;; esac

work="$(mktemp -d -- "${RUNNER_TEMP}/gns3-vm.XXXXXX")"
git bundle create "${work}/kit.bundle" HEAD
cd "${work}"
base="https://cloud.debian.org/images/cloud/${release}/latest"
name="debian-${version}-generic-amd64.qcow2"
curl --fail --location --retry 3 -O "${base}/${name}"
curl --fail --location --retry 3 -o sums "${base}/SHA512SUMS"
awk -v file="${name}" '$2 == file || $2 == "*"file || $2 == "./"file {print $1 "  " file}' sums > image.sha512
sha512sum --check image.sha512
qemu-img resize "${name}" 72G
ssh-keygen -q -t ed25519 -N '' -f key
cat > user-data <<EOF
#cloud-config
users:
  - name: student
    shell: /bin/bash
    groups: [sudo]
    sudo: 'ALL=(ALL) NOPASSWD:ALL'
    ssh_authorized_keys:
      - $(cat key.pub)
EOF
printf 'instance-id: ssa10-test\nlocal-hostname: debian-ssa10\n' > meta-data
cloud-localds seed.iso user-data meta-data
sudo qemu-system-x86_64 -enable-kvm -cpu host -smp 8 -m 16G \
  -drive "file=${name},if=virtio,format=qcow2" \
  -drive file=seed.iso,format=raw,media=cdrom,readonly=on \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22 \
  -display none -serial file:console.log -monitor none -daemonize -pidfile vm.pid
cleanup_vm() {
  local pid
  pid="$(sudo cat vm.pid)" || return 0
  if [[ "${pid}" =~ ^[1-9][0-9]+$ ]]; then
    sudo kill "${pid}" 2>/dev/null || true
  fi
}
trap cleanup_vm EXIT
ssh_options=(-i key -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=known_hosts)
guest() { ssh "${ssh_options[@]}" -p 2222 student@127.0.0.1 "$@"; }
for ((attempt=0; attempt<90; attempt++)); do
  if guest true 2>/dev/null; then break; fi
  sleep 2
done
guest 'cloud-init status --wait && sudo -n true'
scp "${ssh_options[@]}" -P 2222 kit.bundle student@127.0.0.1:kit.bundle
guest 'sudo apt-get update && sudo apt-get install -y git curl && git init --bare --initial-branch=main source.git && git -C source.git fetch "$HOME/kit.bundle" HEAD:refs/heads/main'
# Serve the exact checkout locally inside the VM, exercise the documented pipe,
# then use a fresh SSH login for group membership and the strict final check.
guest 'git -C source.git show main:bootstrap.sh > bootstrap.sh'
# Give APT a fresh index in this disposable guest. The first run must refresh
# it, and the second must work with the populated index.
guest 'sudo install -d /var/lib/apt/lists-ssa10; echo "Dir::State::lists \"/var/lib/apt/lists-ssa10\";" | sudo tee /etc/apt/apt.conf.d/99ssa10-test-index'
for pass in 1 2; do
  printf 'Debian %s, полный запуск %s\n' "${version}" "${pass}"
  guest 'set -o pipefail; curl -fsSL "file://$HOME/bootstrap.sh" | GNS3_REPO_URL="file://$HOME/source.git" bash -s -- --profile full --all --yes'
  guest 'bash "$HOME/.local/share/gns3-debian/project/setup.sh" --profile full --verify'
done
