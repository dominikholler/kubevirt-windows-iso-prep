#!/bin/bash
# Rebuilds a Windows UEFI installer ISO with the no-prompt EFI boot loader the
# media already ships, so Windows Setup starts without "Press any key to boot
# from CD or DVD". The three stages below (extract/validate/swap, rebuild,
# publish) follow the same guestfish -> xorriso -> qemu-img pipeline as the
# modify-windows-iso-file Tekton task in kubevirt/kubevirt-tekton-tasks,
# combined into one script since this runs as a single Job container.
#
# Required env vars:
#   SOURCE_ISO   path to the read-only source disk.img (a completed CDI import)
#   OUTPUT_DIR   writable mount of the versioned output PVC
#   SCRATCH_DIR  writable scratch space (emptyDir), sized for ~2x the ISO
# Optional:
#   MODIFIER_IMAGE_DIGEST  recorded in the output's .build-info.json
set -Eeuo pipefail

: "${SOURCE_ISO:?SOURCE_ISO is required}"
: "${OUTPUT_DIR:?OUTPUT_DIR is required}"
: "${SCRATCH_DIR:?SCRATCH_DIR is required}"

extracted="${SCRATCH_DIR}/extracted-iso-files"
iso_file="${SCRATCH_DIR}/iso-file/disk.iso"
output_tmp="${OUTPUT_DIR}/.disk.img.tmp"
output_final="${OUTPUT_DIR}/disk.img"

# Never overwrite an already-published result: each output PVC has one writer
# and one version.
if [ -e "${output_final}" ]; then
    echo "Refusing to run: ${output_final} already exists. Use a fresh output PVC per build." >&2
    exit 1
fi
rm -f "${output_tmp}"
mkdir -p "${extracted}" "$(dirname "${iso_file}")"

echo "Source ISO: ${SOURCE_ISO}"
source_sha256=$(sha256sum "${SOURCE_ISO}" | cut -d' ' -f1)
echo "Source checksum: sha256:${source_sha256}"

# --- Stage 1: extract and validate (modify-iso-file) -----------------------
# --ro and :ro keep the source mount untouched; the upstream task mutates the
# same PVC in place, which this design's separate read-only source forbids.
guestfish --ro -a "${SOURCE_ISO}" -m /dev/sda:/:ro tar-out / - \
    | tar xf - -C "${extracted}" -m --no-overwrite-dir \
          --owner="$(id -u)" --group="$(id -g)" --no-same-permissions

efi_boot="${extracted}/efi/microsoft/boot"
if [ ! -f "${efi_boot}/efisys_noprompt.bin" ] || [ ! -f "${efi_boot}/cdboot_noprompt.efi" ]; then
    echo "${efi_boot}/efisys_noprompt.bin or ${efi_boot}/cdboot_noprompt.efi not found." >&2
    echo "This task expects Windows media that ships the no-prompt EFI boot loader." >&2
    echo "Found in ${efi_boot}:" >&2
    ls -la "${efi_boot}" >&2 || true
    exit 1
fi

chmod u+w "${extracted}/efi" "${extracted}/efi/microsoft" "${efi_boot}"
chmod u+w "${efi_boot}/efisys.bin" "${efi_boot}/cdboot.efi" \
          "${efi_boot}/efisys_noprompt.bin" "${efi_boot}/cdboot_noprompt.efi"
rm "${efi_boot}/efisys.bin" "${efi_boot}/cdboot.efi"
mv "${efi_boot}/efisys_noprompt.bin" "${efi_boot}/efisys.bin"
mv "${efi_boot}/cdboot_noprompt.efi" "${efi_boot}/cdboot.efi"

# --- Stage 2: rebuild the ISO (create-iso-file) -----------------------------
xorriso -as mkisofs -no-emul-boot \
    -e "efi/microsoft/boot/efisys.bin" \
    -boot-load-size 1 \
    -iso-level 4 \
    -J -l -D -N \
    -joliet-long \
    -relaxed-filenames \
    -V "WINDOWS" \
    -o "${iso_file}" "${extracted}"

# Validate the boot catalog rather than assuming the rebuild preserved a
# usable El Torito entry.
el_torito_report="${SCRATCH_DIR}/el_torito_report.txt"
xorriso -indev "${iso_file}" -report_el_torito plain > "${el_torito_report}" 2>&1
if ! grep -q "El Torito boot img" "${el_torito_report}"; then
    echo "Rebuilt ISO has no usable El Torito boot catalog entry:" >&2
    cat "${el_torito_report}" >&2
    exit 1
fi

# --- Stage 3: publish (convert-iso-file, staged) ----------------------------
qemu-img convert -t writeback -p -O raw "${iso_file}" "${output_tmp}"
output_sha256=$(sha256sum "${output_tmp}" | cut -d' ' -f1)
echo "Output checksum: sha256:${output_sha256}"

build_info=$(printf '{"sourceSha256":"%s","outputSha256":"%s","modifierImageDigest":"%s","builtAt":"%s"}' \
    "${source_sha256}" "${output_sha256}" "${MODIFIER_IMAGE_DIGEST:-unknown}" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)")
printf '%s\n' "${build_info}" > "${OUTPUT_DIR}/.build-info.json"

chmod 0444 "${output_tmp}"
mv "${output_tmp}" "${output_final}"
echo "Published ${output_final} (sha256:${output_sha256})"
# ${OUTPUT_DIR}/.build-info.json on the PVC is the lasting record; this is
# the same line, logged for whoever is watching `oc logs` at build time.
echo "BUILD_INFO_JSON: ${build_info}"
