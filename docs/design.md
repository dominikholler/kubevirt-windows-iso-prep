# Design notes

See `README.md` for the proposal this implements. This page records the
concrete decisions made while implementing it and why.

## Why the rebuild logic looks the way it does

The rebuild logic mirrors
[`modify-windows-iso-file`](https://github.com/kubevirt/kubevirt-tekton-tasks/blob/main/release/tasks/modify-windows-iso-file/modify-windows-iso-file.yaml),
the Tekton task the `windows-efi-installer` pipeline already uses in
production across Windows 10/11 and Server 2022/2025:

1. `guestfish --ro -a <source> -m /dev/sda:/:ro tar-out / -` extracts the
   ISO9660 filesystem.
2. Swap `efi/microsoft/boot/efisys.bin` and `cdboot.efi` for the
   `*_noprompt` variants the media already ships.
3. `xorriso -as mkisofs` rebuilds the ISO with the same El Torito EFI boot
   entry, volume id `WINDOWS`.
4. `qemu-img convert -O raw` turns the rebuilt ISO into a `disk.img`.

Reusing this exact pipeline (bundled into one image and one script instead of
three Tekton steps) means the no-prompt mechanism itself is the same one
already validated in production, rather than a new, unproven one.

Two things are layered on top, because this repo's Job -- unlike the
Tekton task -- publishes to a separate, versioned output PVC instead of
mutating the imported source PVC in place:

- The source is mounted **read-only** (`--ro`/`:ro`), so a failed or retried
  run can never corrupt the import.
- The rebuilt ISO is staged under a temp name, checksummed, and only
  `mv`'d into place as `disk.img` after the El Torito boot catalog is
  validated (`xorriso -report_el_torito plain`). A pre-existing `disk.img`
  on the output PVC makes the Job refuse to run at all: each output PVC is
  single-writer, single-version, never overwritten.

## Why no custom controller, and no wrapper script

`manifests/rebuild-job.yaml` is the entire mechanism: an output PVC and a
Job. There is no controller watching DataVolumes and reconciling Jobs, and no
wrapper script standing between the YAML and `oc` -- README.md's Quickstart
is literally `sed` the four names in, `oc apply`, `oc wait --for=condition=
Complete`. An earlier version of this repo had a `scripts/prepare-iso.sh`
that did the same three things plus a fourth: grep the Job's logs for a
`BUILD_INFO_JSON` marker line and treat its presence as extra proof of
success. That verified nothing `Complete` doesn't already guarantee --
`modify-iso.sh` only reaches that log line after it has published -- so it
was dropped along with the script itself. "Ready" is the Job's own
`Complete` condition; the Job's spec already *is* the record of what was
requested (source PVC, image), so there is nothing left to compare it
against. This keeps the whole mechanism two YAML objects anyone can read
top to bottom, matching the README's explicit first-release scope.

## Known deviations from a "production" build

- `iso-modifier`'s base image (`fedora-minimal` + `libguestfs-tools-c`) pulls
  in a fairly large dependency tree (libvirt daemon packages are a
  transitive dependency of `libguestfs-tools-c`). It works and runs
  unprivileged, but a leaner, purpose-built image (closer to
  `quay.io/kubevirt/tekton-tasks-disk-virt`) is future work.
- Only Windows Server 2025 media has been validated end to end (see
  `docs/validation.md`). Windows 11 is the documented follow-up.
