# Troubleshooting

## Job fails: "... efisys_noprompt.bin or ... cdboot_noprompt.efi not found"

The source media doesn't ship the no-prompt EFI boot loader at
`efi/microsoft/boot/`. The Job's logs list what it actually found there.
Confirm the source is genuine Windows UEFI installer media (not a BIOS-only
or already-repacked ISO) and that the CDI import completed (`Succeeded`, not
just bound).

## Job fails: "Rebuilt ISO has no usable El Torito boot catalog entry"

`xorriso -as mkisofs` ran, but the rebuilt ISO's boot catalog doesn't show the
expected EFI entry. The Job logs include the full `-report_el_torito plain`
output. This usually means the extracted tree is missing or renamed
`efi/microsoft/boot/efisys.bin` after the swap step -- check the extraction
step's output for unexpected path casing.

## Job fails: "Refusing to run: .../disk.img already exists"

The `OUTPUT_NAME` PVC from `manifests/rebuild-job.yaml` already has a
published result. Output PVCs are single-writer, single-version by design --
pick a new `OUTPUT_NAME`/`JOB_NAME` for a new build instead of reusing one.

## `oc wait --for=condition=Complete` times out

Check `oc describe job/<name>` and `oc get events` in the namespace. Common
causes: the `devices.kubevirt.io/kvm` resource isn't available on any node
(confirm the KubeVirt/HCO device plugin is running), or the output/scratch
PVC is stuck `Pending` on a `WaitForFirstConsumer` StorageClass without a
consumer pod -- `manifests/rebuild-job.yaml`'s output PVC doesn't set an
immediate-bind annotation, since the Job pod itself is the first consumer.

## VM never gets past "Press any key to boot from CD or DVD"

This means the CD-ROM volume is still the *original* ISO, not the rebuilt
one. Check `examples/windows-server-2025/vm-boot-test.yaml`'s `win-iso`
volume references the `OUTPUT_NAME` PVC from `manifests/rebuild-job.yaml`,
not the `cdi-import.yaml` source PVC.

## Need to inspect the rebuilt ISO by hand

Run a short-lived pod using the already-built `iso-modifier` image, which
already has `xorriso` -- this avoids installing packages at runtime, which
fails under a restricted SCC (it assigns a non-root UID with no permission to
write the RPM database):

```sh
oc run -n <namespace> inspect-iso --rm -it --restart=Never \
    --image=<iso-modifier-image> \
    --overrides='{"spec":{"containers":[{"name":"inspect-iso","image":"<iso-modifier-image>","command":["bash"],"stdin":true,"tty":true,"volumeMounts":[{"name":"pvc","mountPath":"/pvc"}]}],"volumes":[{"name":"pvc","persistentVolumeClaim":{"claimName":"<output-pvc-name>"}}]}}' \
    -- bash
# inside the pod:
xorriso -indev /pvc/disk.img -report_el_torito plain
```
