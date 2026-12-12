# Cleaning up a pilot run

These commands only touch resources this repo creates -- by name, or by the
`app.kubernetes.io/part-of=kubevirt-windows-iso-prep` label the rebuild Job,
output PVC, and example VMs all carry. They do not use `--all`, so they are
safe to run in a namespace that has other, unrelated workloads too.

```sh
ns=windows-iso-prep   # or whatever namespace you used

oc delete vm,job,dv,pvc -l app.kubernetes.io/part-of=kubevirt-windows-iso-prep -n "$ns"
oc delete dv windows2k25-iso-source -n "$ns"
oc delete pvc windows2k25-boot-test-root-dv windows2k25-installer-root-dv -n "$ns"

# If an in-cluster Build/ImageStream was used to build iso-modifier:
oc delete bc,is -l app.kubernetes.io/part-of=kubevirt-windows-iso-prep -n "$ns"
```

Deleting the DataVolume/PVC releases the imported and rebuilt ISOs
(several GiB each); deleting a VM's root `DataVolumeTemplate` PVC releases
its disk (tens of GiB). `oc get pvc -n "$ns"` should be empty afterward if
storage reclamation matters on your cluster.

**Only delete the whole namespace if it was dedicated to this pilot** --
`oc delete project "$ns"` removes everything in it, including any unrelated
resources a shared namespace might hold:

```sh
oc delete project "$ns"
```
