#!/bin/bash
# Builds a small, non-Windows ISO9660 fixture that has the same
# efi/microsoft/boot layout as real Windows UEFI media, for use in public CI
# where real Windows media cannot be distributed. Requires xorriso; run it
# inside the iso-modifier image (see tests/modify-iso-test.sh) if the host
# doesn't have xorriso installed.
#
# Usage: make-synthetic-iso.sh <output.iso> [--no-noprompt]
set -Eeuo pipefail

out=${1:?usage: make-synthetic-iso.sh <output.iso> [--no-noprompt]}
include_noprompt=1
[[ ${2:-} == --no-noprompt ]] && include_noprompt=0

workdir=$(mktemp -d)
trap 'rm -rf "${workdir}"' EXIT

mkdir -p "${workdir}/src/efi/microsoft/boot" "${workdir}/src/sources"
printf 'PROMPT-EFISYS'    > "${workdir}/src/efi/microsoft/boot/efisys.bin"
printf 'PROMPT-CDBOOT'    > "${workdir}/src/efi/microsoft/boot/cdboot.efi"
if [ "${include_noprompt}" -eq 1 ]; then
    printf 'NOPROMPT-EFISYS' > "${workdir}/src/efi/microsoft/boot/efisys_noprompt.bin"
    printf 'NOPROMPT-CDBOOT' > "${workdir}/src/efi/microsoft/boot/cdboot_noprompt.efi"
fi
printf 'fake-install-wim' > "${workdir}/src/sources/install.wim"
printf 'fake-boot-wim'    > "${workdir}/src/sources/boot.wim"

xorriso -as mkisofs -no-emul-boot \
    -e "efi/microsoft/boot/efisys.bin" \
    -boot-load-size 1 \
    -iso-level 4 \
    -J -l -D -N \
    -joliet-long \
    -relaxed-filenames \
    -V "WINDOWS" \
    -o "${out}" "${workdir}/src" >/dev/null
