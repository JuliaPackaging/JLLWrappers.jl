# Template for the stub libraries in `musl.jl`: a shared library that has no content other than
# a dependency on `soname`, to be searched for in `runpath`.  Both strings are filled in at
# runtime, as are the first 20 bytes, which identify the target.  There is only data in here,
# so the result works for all little-endian targets.  To assemble it, with GNU `as` for x86:
#
#     as --defsym BITS=64 stub.s -o stub.o && objcopy -O binary -j .data stub.o stub64.bin
#     as --defsym BITS=32 stub.s -o stub.o && objcopy -O binary -j .data stub.o stub32.bin

.if BITS == 64
    .macro word x:vararg
        .quad \x
    .endm
    .set EHSIZE, 64
    .set PHENTSIZE, 56
    .set SYMENT, 24
.else
    .macro word x:vararg
        .long \x
    .endm
    .set EHSIZE, 52
    .set PHENTSIZE, 32
    .set SYMENT, 16
.endif

# Nothing is executable, so that a stub can be loaded from a `noexec` file system
.macro phdr type, offset, size, align
    .long \type
    .if BITS == 64
        .long 6                         # PF_R | PF_W
    .endif
    word \offset, \offset, \offset      # offset, vaddr, paddr
    word \size, \size                   # filesz, memsz
    .if BITS == 32
        .long 6
    .endif
    word \align
.endm

.data
start:
    .zero 20                            # e_ident, e_type, e_machine: from the real library
    .long 1                             # e_version
    word 0, EHSIZE, 0                   # e_entry, e_phoff, e_shoff
    .long 0                             # e_flags
    .short EHSIZE, PHENTSIZE, 3         # e_ehsize, e_phentsize, e_phnum
    .short 0, 0, 0                      # no sections

    phdr 1, 0, end-start, 0x10000                           # PT_LOAD
    phdr 2, dynamic-start, dynamic_end-dynamic, 8           # PT_DYNAMIC
    phdr 0x6474e551, 0, 0, 16                               # PT_GNU_STACK

dynamic:
    word 1, soname - strtab             # DT_NEEDED
    word 29, runpath - strtab           # DT_RUNPATH
    word 4, hash - start                # DT_HASH
    word 5, strtab - start              # DT_STRTAB
    word 6, symtab - start              # DT_SYMTAB
    word 10, end - strtab               # DT_STRSZ
    word 11, SYMENT                     # DT_SYMENT
    word 0, 0                           # DT_NULL
dynamic_end:

hash:
    .long 1, 1, 0, 0                    # 1 bucket, 1 chain, both empty
symtab:
    .zero SYMENT                        # the null symbol

    .org 0x200                          # STUB_SONAME in `musl.jl`
strtab:
soname:
    .zero 0x100                         # NAME_MAX + 1
runpath:                                # the end of the template
    .set end, start + 0x10000           # STUB_SIZE in `musl.jl`
