#!/usr/bin/env bash
# Builds and installs Immortal for Arch Linux:  arch/install.sh [FOLDER of a package]
set -euo pipefail
cd "$(dirname "$0")/.."
lib=${1:-}/usr/lib
for name in recorder ask; do # static: they bring nothing along into memory
  install -d "$lib/immortal"; cc -O2 -Wall -Wextra -static "tools/immortal-$name.c" -o "$lib/immortal/immortal-$name"
done
# shellcheck disable=SC2046
cc -O2 -Wall tools/immortal-beep.c -o "$lib/immortal/immortal-beep" $(pkg-config --cflags --libs libpipewire-0.3) -lm
install -m 644 tools/immortal.sh "$lib/immortal/keeper.sh"
install -m 644 tools/one-pull.awk "$lib/immortal/"
install -m 755 arch/start arch/conf arch/report "$lib/immortal/"
install -Dm 755 arch/generator "$lib/systemd/system-generators/immortal"
install -Dm 644 -t "$lib/systemd/system" arch/*.service arch/*.path
install -Dm 644 arch/hook "$lib/initcpio/install/immortal"
install -Dm 755 arch/immortal "${1:-}/usr/bin/immortal"
install -d "${1:-}/etc"; ln -sf /run/multipath.conf "${1:-}/etc/multipath.conf"
