# Validation record

This page records how the no-prompt-boot mechanism and the cluster handoff
were verified for this repository's first implementation pass. It will be
updated as later milestones (Windows 11, image lifecycle, etc.) are
validated.

## Synthetic fixture (every CI run)

`tests/modify-iso-test.sh` builds `iso-modifier` and runs it against
`tests/fixtures/make-synthetic-iso.sh` output, checking:

- the happy path publishes `disk.img` + `.build-info.json`, and the
  published `efisys.bin`/`cdboot.efi` actually contain the no-prompt
  fixture's content, not just that the files exist;
- re-running against an already-published output PVC fails, and `disk.img`'s
  checksum is byte-for-byte identical before and after that failed run;
- an ISO missing the `*_noprompt` files fails clearly and publishes nothing.

Run it locally with `tests/modify-iso-test.sh` (requires Podman or Docker).

## Live cluster run (milestone 1 + 2)

Run against an OpenShift Virtualization 5.1.0 (KubeVirt) cluster, namespace
`windows-iso-prep`, on 2026-12-12.

**Source media:** the Windows Server 2025 Evaluation ISO at the stable
Microsoft URL already used by
[`kubevirt-example-vms`](https://github.com/dominikholler/kubevirt-example-vms/blob/main/vms/windows2k25-installer.yaml)
(`26100.32230.260111-0550...SERVER_EVAL_x64FRE_en-us.iso`), imported via
`examples/windows-server-2025/cdi-import.yaml` into an 11Gi Filesystem PVC.
Import reached `Succeeded` at 100% progress.

**Build:** `iso-modifier` was built in-cluster from `iso-modifier/Containerfile`
via an OpenShift `BuildConfig`/`ImageStream` (`manifests/build.yaml`, `oc
start-build --from-dir=iso-modifier`) and pushed to the internal registry.

**Rebuild Job:** created with what is now `manifests/rebuild-job.yaml` (at the
time, a `scripts/prepare-iso.sh` wrapper around the equivalent of the
README's Quickstart commands; the wrapper was later removed -- see
`docs/design.md` -- but the manifest and the Job it ran are unchanged).
Waited for `Complete`; the Job logged:

```
{"sourceSha256":"0ff30e2813e3c568c099271f69bc2bd18ead51d815625c29dc0c2f43359a384b",
 "outputSha256":"89899222f1acbe4ef5735409743e3599d3c8f281ecaec6ee5c80318289b8f6b6",
 "modifierImageDigest":"...@sha256:1839f1d65b139416743b391b7ed0b35e22cab34f882e8c246579c213fe885ab3",
 "builtAt":"2026-12-12T21:21:37Z"}
Ready: PersistentVolumeClaim/windows2k25-iso-noprompt-v1 in namespace windows-iso-prep
```

The extraction step confirmed the real media's `efi/microsoft/boot/` paths are
lowercase, matching the upstream Tekton task's assumption exactly (no
case-insensitive fallback was needed). `xorriso -report_el_torito plain`
confirmed a usable El Torito EFI entry in the rebuilt ISO before it was
published.

**Boot test:** `examples/windows-server-2025/vm-boot-test.yaml` applied with
`WINDOWS_ISO_PVC=windows2k25-iso-noprompt-v1`. The
`VirtualMachineInstance` started at `21:25:08Z`. Console screenshots taken via
`vnc/screenshot` (no keystrokes were ever sent):

| Time | Elapsed | Screenshot |
|---|---|---|
| 21:27:00Z | ~1m52s | `docs/images/windows2k25-boot-tianocore.png` -- TianoCore/UEFI splash, already past the boot-loader prompt stage |
| 21:27:48Z | ~2m40s | `docs/images/windows2k25-setup-noprompt.png` -- "Windows Server Setup: Select language settings" |

"Press any key to boot from CD or DVD" never appeared, and Setup reached its
first interactive screen entirely on its own -- confirming the no-prompt
rebuild works end to end on real Windows Server 2025 UEFI media, not just the
synthetic fixture.

### Deviations found during this run

- No case-insensitivity handling was needed for `efi/microsoft/boot` (see
  above) -- `docs/design.md`'s risk note about path casing didn't materialize.
- `securityContext.fsGroup: 107` (the value documented in the KubeVirt storage
  guide for `disk.img` ownership) is rejected by OpenShift's restricted SCCs
  (`107 is not an allowed group`). `manifests/rebuild-job.yaml` uses
  `supplementalGroups: [107]` instead, which restricted SCCs do allow, to read
  the CDI-owned source `disk.img` (mode `0660`, owner `107:107`).

## Live cluster run (milestone 3: golden image)

Run in the same namespace immediately after the above, using
`examples/windows-server-2025/golden-image.yaml`. The
`windows2k25-installer` VM reached `Running` at `21:45:14Z` and
`Stopped` at `21:59:59Z` (~15 minutes): Setup partitioned the disk, installed
Windows Server 2025 Standard Evaluation, loaded the VirtIO storage driver
mid-install, installed the rest of the VirtIO drivers and the QEMU guest
agent via `post-install.ps1`, generalized, and shut down -- unattended,
start to finish, with no key press at any point. `windows2k25-golden-image`
(the `DataSource` wrapping the installer's root disk) existed afterward.

Not yet verified: booting a VM cloned from `windows2k25-golden-image` (see
README.md's "Suggested first issue").

