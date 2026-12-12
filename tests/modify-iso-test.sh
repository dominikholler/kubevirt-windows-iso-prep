#!/bin/bash
# Exercises iso-modifier's happy path and the two failure paths the design
# requires: never publish on an unexpected layout, and never overwrite an
# already-published result. Runs the built image with Podman/Docker; no
# cluster or host install of xorriso required (fixtures are built with the
# xorriso bundled in the image under test).
#
# Usage: tests/modify-iso-test.sh [image]  (default: localhost/iso-modifier:test)
set -Eeuo pipefail

image=${1:-localhost/iso-modifier:test}
repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
runtime=$(command -v podman || command -v docker)

workdir=$(mktemp -d)
trap 'rm -rf "${workdir}"' EXIT
pass=0
fail=0

# Copy the fixture script into workdir (under /tmp) rather than bind-mounting
# it from the repo checkout: the repo may live on a filesystem (e.g. virtiofs
# in a VM/sandbox) that doesn't support the SELinux relabeling `:z` needs.
mkdir -p "${workdir}/fixtures"
cp "${repo_root}/tests/fixtures/make-synthetic-iso.sh" "${workdir}/fixtures/"

make_fixture() {
    local out_iso=$1 extra_arg=${2:-}
    local dir base
    dir=$(dirname "${out_iso}") base=$(basename "${out_iso}")
    "${runtime}" run --rm --entrypoint '' \
        -v "${workdir}/fixtures:/fixtures:z" -v "${dir}:/out:z" \
        "${image}" bash "/fixtures/make-synthetic-iso.sh" "/out/${base}" "${extra_arg}"
}

run_modifier() {
    local source_iso=$1 output_dir=$2 scratch_dir=$3
    "${runtime}" run --rm \
        -v "${source_iso}:/source/disk.img:ro,z" \
        -v "${output_dir}:/output:z" \
        -v "${scratch_dir}:/scratch:z" \
        -e SOURCE_ISO=/source/disk.img -e OUTPUT_DIR=/output -e SCRATCH_DIR=/scratch \
        -e MODIFIER_IMAGE_DIGEST=test \
        "${image}"
}

# read_iso_file <iso> <path-inside-iso>: prints the file's content, using the
# xorriso already bundled in the image under test.
read_iso_file() {
    local iso=$1 path=$2
    "${runtime}" run --rm --entrypoint '' -v "${iso}:/in.iso:ro,z" "${image}" \
        bash -c "xorriso -indev /in.iso -osirrox on -extract '${path}' /tmp/out >/dev/null 2>&1 && cat /tmp/out"
}

check() {
    local description=$1 expected=$2 actual=$3
    if [ "${actual}" -eq "${expected}" ]; then
        echo "ok   - ${description}"
        pass=$((pass + 1))
    else
        echo "FAIL - ${description} (expected exit ${expected}, got ${actual})"
        fail=$((fail + 1))
    fi
}

check_eq() {
    local description=$1 expected=$2 actual=$3
    if [ "${actual}" = "${expected}" ]; then
        echo "ok   - ${description}"
        pass=$((pass + 1))
    else
        echo "FAIL - ${description} (expected '${expected}', got '${actual}')"
        fail=$((fail + 1))
    fi
}

echo "== building image =="
"${runtime}" build -t "${image}" -f "${repo_root}/iso-modifier/Containerfile" "${repo_root}/iso-modifier"

echo "== happy path: swaps boot files and publishes =="
mkdir -p "${workdir}/good/output" "${workdir}/good/scratch"
make_fixture "${workdir}/good/fixture.iso"
set +e
run_modifier "${workdir}/good/fixture.iso" "${workdir}/good/output" "${workdir}/good/scratch"
check "happy path exits 0" 0 $?
set -e
[ -f "${workdir}/good/output/disk.img" ] || { echo "FAIL - disk.img was not published"; fail=$((fail + 1)); }
[ -f "${workdir}/good/output/.build-info.json" ] || { echo "FAIL - .build-info.json was not written"; fail=$((fail + 1)); }
check_eq "published efisys.bin has the no-prompt content" "NOPROMPT-EFISYS" \
    "$(read_iso_file "${workdir}/good/output/disk.img" /efi/microsoft/boot/efisys.bin)"
check_eq "published cdboot.efi has the no-prompt content" "NOPROMPT-CDBOOT" \
    "$(read_iso_file "${workdir}/good/output/disk.img" /efi/microsoft/boot/cdboot.efi)"

echo "== refuses to overwrite an already-published output =="
before_sha256=$(sha256sum "${workdir}/good/output/disk.img" | cut -d' ' -f1)
set +e
run_modifier "${workdir}/good/fixture.iso" "${workdir}/good/output" "${workdir}/good/scratch"
check "re-run against published output exits non-zero" 1 $?
set -e
after_sha256=$(sha256sum "${workdir}/good/output/disk.img" | cut -d' ' -f1)
check_eq "disk.img is byte-for-byte unchanged after the refused re-run" "${before_sha256}" "${after_sha256}"

echo "== fails clearly when no-prompt boot files are missing =="
mkdir -p "${workdir}/bad/output" "${workdir}/bad/scratch"
make_fixture "${workdir}/bad/fixture.iso" --no-noprompt
set +e
run_modifier "${workdir}/bad/fixture.iso" "${workdir}/bad/output" "${workdir}/bad/scratch"
check "missing no-prompt files exits non-zero" 1 $?
set -e
[ -e "${workdir}/bad/output/disk.img" ] && { echo "FAIL - disk.img must not exist after a failed run"; fail=$((fail + 1)); }

echo
echo "${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
