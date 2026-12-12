#!/usr/bin/env bash
# Общие списки для проверки, установки и тестов на обеих версиях Debian.
base_packages=(
  build-essential cmake libelf-dev libpcap-dev libcap2-bin git
  python3 python3-pip python3-venv python3-dev pipx python3-pyqt6
  python3-pyqt6.qtsvg python3-pyqt6.qtwebsockets
  libxcb-cursor0 libxcb-xinerama0 libxkbcommon-x11-0 libgl1 libegl1
  curl ca-certificates tar unzip xterm inetutils-telnet
)
full_packages=(
  qemu-system-x86 qemu-utils libvirt-daemon-system libvirt-daemon-driver-qemu
  libvirt-clients
)
virt_tool_packages=(virt-manager virtinst ovmf ssh-askpass)
