# musl's dynamic loader matches a `DT_NEEDED` entry only against libraries that were
# themselves found by *name* (it ignores `DT_SONAME`), and JLLs load everything by *path*.
# So on musl a library cannot see its dependencies from other JLLs, even though they are
# already loaded (https://github.com/JuliaLang/julia/issues/40556).
#
# The workaround, suggested by musl's maintainer
# (https://www.openwall.com/lists/musl/2025/08/24/2), is to have musl find each library by
# name first.  For `/artifact/lib/libfoo.so` with SONAME `libfoo.so.1` we generate a stub
# library that contains nothing but
#
#     DT_NEEDED  libfoo.so.1
#     DT_RUNPATH /artifact/lib:/dependency1/lib:/dependency2/lib:...
#
# `dlopen`ing the stub loads `/artifact/lib/libfoo.so.1`.  This has two effects:
#
#  * musl records the name `libfoo.so.1` for it, which later `DT_NEEDED` entries match.  This
#    has to happen before the library is opened by path, which would fix a different name.
#  * musl searches the RUNPATH of the stub for the dependencies of `libfoo.so.1`, too.  It
#    recognizes those that are already loaded by their device and inode.  This is for
#    libraries that weren't loaded through a stub, and so don't have the right name: those of
#    the stdlib JLLs and of LazyJLLWrappers.

using Base.Libc: Libdl

const is_musl = Sys.islinux() && occursin("musl", Sys.MACHINE)

# A template for the stubs, made from `stub.s`, and the offsets of the strings in it
const STUB_TEMPLATE_PATH = joinpath(@__DIR__, "stub$(Sys.WORD_SIZE).bin")
include_dependency(STUB_TEMPLATE_PATH)
const STUB_TEMPLATE = read(STUB_TEMPLATE_PATH)
const STUB_SONAME = 0x200
const STUB_SIZE = 0x10000

"""
    make_stub(path, soname, libdirs) -> Vector{UInt8}

The contents of a stub that loads the library at `path` by the name `soname`, and lets it
find its dependencies in `libdirs`.  The rest of the stub, up to `STUB_SIZE`, is zero.
"""
function make_stub(path::String, soname::String, libdirs::Vector{String})
    # Directories with characters that are special in a RUNPATH can't be escaped
    dirs = filter(d -> !any(in(d), (':', '$', '\n')), [dirname(path); libdirs])
    stub = vcat(STUB_TEMPLATE, codeunits(join(unique(dirs), ':')))
    length(stub) < STUB_SIZE || error("too many library directories")
    copyto!(stub, 1, read(path, 20))    # e_ident, e_type, e_machine
    copyto!(stub, STUB_SONAME + 1, codeunits(soname))
    return stub
end

"""
    with_stub_file(f, stub::Vector{UInt8}; memfd=true)

Call `f` with a path from which `stub` can be `dlopen`ed.  This is an anonymous in-memory
file if possible, so that no writable directory is needed, and a temporary file otherwise.

The file is gone afterwards.  That's fine for a library that was loaded: its mapping keeps the
inode in use, so musl, which identifies libraries by inode, can't confuse it with a later one.
"""
function with_stub_file(f, stub::Vector{UInt8}; memfd::Bool=true)
    fd = Cint(-1)
    if memfd && isdir("/proc/self/fd")
        fd = ccall(:memfd_create, Cint, (Cstring, Cuint), "jll_stub", 1)    # MFD_CLOEXEC
    end
    path, io = fd == -1 ? mktemp() : ("/proc/self/fd/$(fd)", fdio(fd, true))
    try
        write(io, stub)
        truncate(io, STUB_SIZE)
        flush(io)
        return f(path)
    finally
        close(io)
        fd == -1 && rm(path)
    end
end

"""
    musl_preload(path, soname, flags, libdirs) -> Bool

Load the library at `path` by the name `soname`, before it is `dlopen`ed by its path, and let
it find its dependencies in `libdirs`.  This is best-effort: if it returns `false`, the
`dlopen` that follows acts as it would have without this.
"""
function musl_preload(path::String, soname::String, flags::Integer, libdirs::Vector{String})
    try
        # The name must lead to this library and not to another one
        Base.samefile(joinpath(dirname(path), soname), path) || return false
        return with_stub_file(make_stub(path, soname, libdirs)) do file
            Libdl.dlopen(file, flags; throw_error=false) !== nothing
        end
    catch e
        @warn("Could not make the dependencies of $(path) known to musl's dynamic loader",
              exception=(e, catch_backtrace()), maxlog=1)
        return false
    end
end
