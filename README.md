# KubeVirt Windows ISO Prep

Prepare no-prompt Windows UEFI installer media for KubeVirt with a Kubernetes Job, without requiring Tekton.

**Status: milestone 1 and 2 implemented and verified.** No-prompt UEFI boot and the cluster handoff (`iso-modifier/`, `manifests/rebuild-job.yaml`) are implemented and were verified end to end against a real Windows Server 2025 evaluation ISO on a live OpenShift Virtualization cluster -- see `docs/validation.md`. Windows 11 is a follow-up after the same checks pass for its media.

## The idea

Windows UEFI installer media ships two El Torito boot loaders: the one Setup
actually boots from, which waits for a key press ("Press any key to boot
from CD or DVD"), and an unused no-prompt variant sitting right next to it at
`efi/microsoft/boot/{efisys,cdboot}_noprompt.{bin,efi}`
([background](https://learn.microsoft.com/en-us/archive/blogs/jhoward/hyper-v-generation-2-virtual-machines-part-9)).
Swapping the prompt boot loader for the no-prompt one -- the same swap the
`windows-efi-installer` Tekton pipeline already does in production -- removes
the one manual step that every other unattended-installation approach for
KubeVirt still has.

This repo does that swap as two plain Kubernetes objects, with no Tekton and
no custom controller: `manifests/rebuild-job.yaml` declares a versioned
output PVC and a `Job` that runs `iso-modifier/modify-iso.sh` -- extract the
source ISO with `guestfish`, swap in the no-prompt loader, rebuild with
`xorriso`, and publish the result read-only as a new PVC any KubeVirt VM can
attach as an installer CD-ROM. The source is never written to, and the Job
only ever publishes a result it has checksummed and validated. "Ready" is
nothing more than the Job's own `Complete` condition -- see `docs/design.md`
for why.

## Goal and scope

Remove the “Press any key to boot from CD or DVD” step from unattended provisioning. The core of the project (`iso-modifier/`, `manifests/`) takes a user-supplied Windows ISO and produces a separate PVC that a KubeVirt VM can attach as a read-only installer CD-ROM -- it does not itself create the VM, provide an answer file or VirtIO drivers, install Windows, or publish a golden image. `examples/windows-server-2025/golden-image.yaml` shows the no-prompt ISO used end to end through a full unattended install, as an example built on top of (not part of) that core. Legacy BIOS, cross-namespace sharing, and a custom controller are out of scope for the first release. Do not distribute Microsoft media or rebuilt ISOs in this repository, its container images, or its public CI artifacts.

## Quickstart: an unattended Windows Server 2025 golden image

This takes a Windows Server 2025 Evaluation ISO all the way to a generalized,
ready-to-clone golden image with no manual interaction at any point --
adapted from
[`windows2k25-installer.yaml`](https://github.com/dominikholler/kubevirt-example-vms/blob/main/vms/windows2k25-installer.yaml)
in `kubevirt-example-vms`, with its installer ISO replaced by the no-prompt
one this repo produces. See `examples/windows-server-2025/README.md` for
both this and a smaller boot-only example, and `docs/validation.md` for a
recorded run.

```sh
set -euo pipefail   # stop at the first failure -- e.g. don't install Windows
                     # from a Job that never finished rebuilding the ISO
oc new-project windows-iso-prep   # or any namespace
cd examples/windows-server-2025

# 1. Import the Windows Server 2025 Evaluation ISO.
oc apply -f cdi-import.yaml
oc wait --for=jsonpath='{.status.phase}'=Succeeded dv/windows2k25-iso-source --timeout=30m

# 2. Build iso-modifier in-cluster (no external registry needed).
oc apply -f ../../manifests/build.yaml
oc start-build iso-modifier --from-dir=../../iso-modifier --follow
MODIFIER_IMAGE=$(oc get istag iso-modifier:latest -o jsonpath='{.image.dockerImageReference}')

# 3. Rebuild the ISO without the "press any key" prompt: fill in
#    manifests/rebuild-job.yaml (an output PVC and the Job that fills it)
#    and wait for the Job's own Complete condition -- that is "ready".
sed -e 's/${OUTPUT_NAME}/windows2k25-iso-noprompt-v1/g' \
    -e 's/${JOB_NAME}/windows2k25-iso-noprompt-v1-build/g' \
    -e 's/${SOURCE_PVC}/windows2k25-iso-source/g' \
    -e "s#\${MODIFIER_IMAGE}#$MODIFIER_IMAGE#g" \
    ../../manifests/rebuild-job.yaml | oc apply -f -
# If this fails or times out: `oc logs job/windows2k25-iso-noprompt-v1-build`
# has the reason; see docs/troubleshooting.md. Don't continue to step 4 --
# `set -euo pipefail` above already stops this script here on failure.
oc wait --for=condition=Complete job/windows2k25-iso-noprompt-v1-build --timeout=30m

# 4. Install Windows Server 2025 unattended, start to finish, to a golden image.
sed "s/\${NAMESPACE}/$(oc project -q)/" golden-image.yaml | oc apply -f -
oc get vm windows2k25-installer -w   # watch for "Stopped"
```

`windows2k25-installer` partitions its disk, installs Windows Server 2025,
loads the VirtIO storage driver during Setup, installs the rest of the
VirtIO drivers and the QEMU guest agent, generalizes, and shuts down on its
own -- typically in 15-30 minutes. Once `oc get vm` reports `Stopped`, the
`windows2k25-golden-image` `DataSource` it leaves behind is ready to clone
VMs from, the same way `kubevirt-example-vms`'s own golden-image DataSources
are used by its VM templates.

## How it works

1. **Source:** a completed CDI import (`Succeeded`, not just bound) on a `Filesystem` PVC, in the same namespace as everything else, mounted read-only by the Job.
2. **Rebuild:** `modify-iso.sh` extracts the ISO, swaps in the no-prompt EFI boot files, rebuilds it with `xorriso`, and checks the rebuilt boot catalog -- failing clearly, and publishing nothing, if the layout isn't what it expects.
3. **Publish:** the result is staged, checksummed, and only then renamed to `disk.img` on the output PVC. Each output PVC is single-build: the Job refuses to run if `disk.img` already exists there.
4. **Consume:** a VM attaches the output PVC read-only as a SATA CD-ROM, root disk first. See `docs/design.md` for the reasoning behind each of these, including where this deviates from the upstream Tekton task it's based on.

## Repository layout

```text
README.md                      Project overview and roadmap
LICENSE                        Project code license
iso-modifier/                  Containerfile and ISO rebuild script (modify-iso.sh)
manifests/                     Output PVC + rebuild Job, and an in-cluster Build
examples/windows-server-2025/  CDI import, boot-only test, and golden-image examples
docs/                          Design, validation record, troubleshooting, cleanup
tests/                         Synthetic fixtures and failure-path tests
.github/workflows/             Lint and a synthetic-fixture build/test
```

## Implementation milestones

1. **Prove no-prompt boot on the exact Server 2025 ISO.** *(done, see `docs/validation.md`)* Build the modifier, compare Setup payload hashes, inspect the EFI catalog, and verify that Windows Setup starts without keyboard input or a follow-up boot menu. Measure peak scratch usage before setting resource limits.
2. **Prove the cluster handoff.** *(done, see `docs/validation.md`)* The Job and output PVC. Test security-policy admission, output ownership, PVC attachment and topology, delayed binding, unexpected media layout, insufficient space, and interruption/retry. Failed runs must leave the source unchanged and must not report a partial output as ready.
3. **Ship an experimental `v0.1` after end-to-end validation.** `examples/windows-server-2025/golden-image.yaml` (see the Quickstart above) is the unattended Setup -> first reboot -> driver/guest-agent install -> generalize-and-shutdown flow; `docs/validation.md` records how far a live run got. A bootable-clone check and a versioned, digest-pinned modifier image release are still open. Use synthetic fixtures in public CI and run Windows media checks separately.

**Suggested first issue:** Pin and publish a versioned `iso-modifier` image, and verify a VM cloned from `windows2k25-golden-image` boots and passes guest checks.

## Related projects and references

- [`windows-efi-installer` 5.0.0 on Artifact Hub](https://artifacthub.io/packages/tekton-pipeline/redhat-pipelines/windows-efi-installer/5.0.0) — End-to-end Tekton pipeline that installs Windows 10, Windows 11, Windows Server 2022, or Windows Server 2025 into a DataVolume suitable as a golden image. Each Windows version needs a matching `unattend.xml`.
- [`modify-windows-iso-file.yaml` in `kubevirt/kubevirt-tekton-tasks`](https://github.com/kubevirt/kubevirt-tekton-tasks/blob/main/release/tasks/modify-windows-iso-file/modify-windows-iso-file.yaml) — Implementation reference for using the no-prompt boot files and rebuilding the ISO. This proposal takes inspiration from the task without requiring Tekton at runtime.
- [`dominikholler/kubevirt-example-vms`](https://github.com/dominikholler/kubevirt-example-vms) — Unattended Windows installation and golden-image examples for KubeVirt and OpenShift Virtualization. A reference consumer, not a dependency.
