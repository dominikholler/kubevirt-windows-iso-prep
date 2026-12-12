# Windows Server 2025 example

Two examples share the same imported source ISO and rebuilt no-prompt ISO:

- `vm-boot-test.yaml` -- the smallest possible proof that no-prompt UEFI boot
  works: a blank disk and the rebuilt ISO as a CD-ROM, nothing else.
- `golden-image.yaml` -- the full flow from ISO import to a Windows Server
  2025 golden image, adapted from
  [`windows2k25-installer.yaml`](https://github.com/dominikholler/kubevirt-example-vms/blob/main/vms/windows2k25-installer.yaml)
  in `kubevirt-example-vms` (this repo's "reference consumer"), with its
  `win-iso` volume pointed at the no-prompt ISO this repo produces instead of
  a fresh import.

## Shared setup: import and rebuild

Both options need `windows2k25-iso-noprompt-v1` to exist first -- see the
top-level `README.md`'s Quickstart, steps 1-3 (import `cdi-import.yaml`,
build `iso-modifier`, fill in and apply `../../manifests/rebuild-job.yaml`).

## Option A: minimal boot test

```sh
sed "s/\${WINDOWS_ISO_PVC}/windows2k25-iso-noprompt-v1/" vm-boot-test.yaml | oc apply -f -
virtctl start windows2k25-boot-test
```

### What "success" looks like

Within a few minutes of the VM reaching `Running` (the recorded run in
`docs/validation.md` took about 2m40s), a console screenshot

```sh
oc get --raw /apis/subresources.kubevirt.io/v1/namespaces/<ns>/virtualmachineinstances/windows2k25-boot-test/vnc/screenshot > screenshot.png
```

shows Windows Setup's first screen, "Select language settings" -- **never**
"Press any key to boot from CD or DVD" -- without anything sending
keystrokes to the console. This VM intentionally stops there: with no answer
file and no input, Setup can't get past its first screen; reaching disk
selection would need both.

### Cleanup

```sh
oc delete -f vm-boot-test.yaml
oc delete pvc windows2k25-boot-test-root-dv
```

## Option B: full flow to a golden image

```sh
sed "s/\${NAMESPACE}/$(oc project -q)/" golden-image.yaml | oc apply -f -
```

`windows2k25-installer` partitions its blank root disk, installs Windows
Server 2025 Standard Evaluation (Desktop Experience), loads the VirtIO
storage driver during Setup (`E:\viostor\2k25\amd64`, from the
`virtio-win-rhel9` containerDisk), installs the rest of the VirtIO drivers
and the QEMU guest agent via `post-install.ps1` in audit mode, then
generalizes and shuts down -- unattended, start to finish, with no key press
at any point.

### What "success" looks like

`oc get vm windows2k25-installer -w` eventually reports `Stopped` after the
VM reboots once from the installed disk and runs `post-install.ps1`. At that
point `windows2k25-golden-image` (a `DataSource` wrapping the installer's
root disk) is ready to clone VMs from, the same way
`kubevirt-example-vms`'s `windows2k25-golden-image` is used by its
`templates/windows2k25-vm.yaml`.

A full install takes on the order of 15-30 minutes; see `docs/validation.md`
for the run recorded against this repo, including how long each stage took.

### Cleanup

```sh
oc delete -f golden-image.yaml
oc delete pvc windows2k25-installer-root-dv
```

## Shared cleanup

```sh
oc delete pvc windows2k25-iso-noprompt-v1
oc delete dv windows2k25-iso-source
```
