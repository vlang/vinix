# Symbolize a user stack offline

`vinix-stack-symbolize` combines a private `vinix-diagnostics stack` report
with the corresponding `/proc/PID/maps` file and exact ELF objects. Run it on
a trusted macOS or Linux workstation with the V compiler. It reads evidence
files and writes a private JSON report to standard output. [Collect a stack sample](system-diagnostics.md#sample-a-user-stack)

## Collect and verify the input

Capture the stack and maps while the same process is blocked, with the
credentials that already allow inspection. Check the process identity and
compare the maps immediately before and after the sample. If the process or
mappings change, take a fresh sample. Preserve the original mapped executable
and library bytes from that process incarnation. Keep the evidence private
because it contains runtime addresses and can include mapping paths.

```sh
umask 077
cat "/proc/$pid/maps" > maps.before
vinix-diagnostics stack "$pid" > stack.json
cat "/proc/$pid/maps" > maps
cmp maps.before maps && sha256sum stack.json maps application.elf
```

In this example, `application.elf` is the preserved ELF that provided a
mapping such as `/opt/work/application` in the recorded maps file. Record
its digest alongside the capture. A matching hash proves the tool read
the pinned bytes. Determining which ELF the process loaded and whether
the files describe the same process incarnation requires capture evidence
from the operator. A hash calculated later for an unrelated ELF cannot
establish that relationship.

## Resolve the captured addresses

```sh
v -cc cc -o /tmp/vinix-stack-symbolize tools/user-stack-symbolize
/tmp/vinix-stack-symbolize stack.json "$STACK_SHA256" maps "$MAPS_SHA256" \
  /opt/work/application application.elf "$ELF_SHA256" > symbolized.json
```

Supply each additional object as another `MAPPED_PATH ELF ELF_SHA256`
group. The tool accepts up to 16 groups and processes the original stack in
order. Supply the mapped path verbatim from the capture. The tool checks
that each selected path has a single device and inode identity among its
executable mappings. It checks each SHA-256 over the same bytes it parses.
Input files must be regular and their final path components must be direct
files. The size limits are 4 KiB for the stack, 2 MiB for maps, and 128 MiB
for each object.

Each frame reports the original runtime address and a status. A resolved
frame adds the ELF digest, link-time address, function name and offset
within the function. The tool preserves the exact supplied addresses.
A saved return address can point to the instruction after the call.
`object_missing` means there is a named executable mapping without a
supplied ELF. `unmapped` covers anonymous, deleted, or unavailable mappings.
`symbol_missing` means a verified load address has no covering function
symbol in the supplied object. Conflicting load or function ranges refuse
the report.

The tool supports Vinix AArch64 and x86-64 little-endian ELF64 executables
and shared objects. It uses the executable `PT_LOAD` file offset and virtual
address to handle position-independent binaries. It reads nonempty function
ranges from the ELF's symbol tables. Build with function symbols for the
best coverage. Unwind information and source-line tables are outside this
report format.

## Qualification

The native V tests cover stack status and bounds, mapping errors and
identity collisions, aligned relocation against ELF segment offsets,
fixed-address executables and malformed symbol names.

```sh
v -cc cc test tools/user-stack-symbolize
v -path '@vlib|@vmodules|tests/hardware-platform' run \
  tests/user-stack-symbolize/run.v aarch64 /path/to/kernel \
  /tmp/vinix-stack-symbolize /path/to/new-state-dir
```

Use `x86_64` with the matching kernel for the x86-64 fixture. The guest runner
requires a kernel with user-stack sampling and the hardware test cross
toolchain for the selected target. It builds a PIE with frame pointers,
captures maps around a real pipe-blocked stack sample, and checks the
function name and refusal of changed evidence digests.
[Hardware test setup](../tests/hardware-platform/README.md)

Revision `0274e296a` passed on AArch64 HVF and x86-64 TCG. Each guest
captured the production stack report and stable maps for a pipe-blocked
PIE process. The host resolved the saved instruction to
`stack_fixture_block` at its link-time address and refused a changed pin
for each input. Six native cases passed with AddressSanitizer and
UndefinedBehaviorSanitizer. The command also linked as an x86-64 musl
executable.

The complete workspaces and tool binaries are in
`~/.local/state/vinix/section18-stack-symbols`. The boot kernels are
retained in `~/.local/state/vinix/section18-managed-dns-final` and pinned
in the stack workspace. The verified sibling `.inventory.json` has SHA-256
`753552fd96acc6d85181babbe3c55645b16bda5519bd2e78c400ba23b2576c20`.
