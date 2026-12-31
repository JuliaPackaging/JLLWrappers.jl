macro declare_library_product(product_name, product_soname)
    handle_name = Symbol(string(product_name, "_handle"))
    get_path_name = Symbol(string("get_", product_name, "_path"))
    path_name = Symbol(string(product_name, "_path"))
    @static if VERSION < v"1.6.0-DEV"
        lib_declaration = quote
            # On Julia 1.5-, this must be `const` and must be the SONAME
            const $(product_name) = $(product_soname)
        end
    else
        lib_declaration = quote
            # On Julia 1.6+, this doesn't have to be `const`!  Thanks Jeff!
            @static if $global_typeassert_available
                $(product_name)::String = ""
            else
                $(product_name) = ""
            end
            # Needed by `@init_library_product`
            @static if $is_musl
                const $(Symbol(product_name, "_soname")) = $(product_soname)
            end
        end
    end

    return excat(
        quote
            # These will be filled in by init_library_product()
            @static if $global_typeassert_available
                $(handle_name)::Ptr{Cvoid} = C_NULL
                $(path_name)::Union{Nothing,String} = $(emit_preference_path_load(string(product_name, "_path")))
            else
                $(handle_name) = C_NULL
                $(path_name) = $(emit_preference_path_load(string(product_name, "_path")))
            end
            function $(get_path_name)()
                return $(path_name)::String
            end
        end,
        lib_declaration,
    )
end

function init_new_library_product(product_name, path_name)
    @static if VERSION < v"1.6.0-DEV"
        return nothing
    else
        return quote
            # Initialize non-const variable export with the path to this product
            global $(product_name) = $(path_name)::String
        end
    end
end

macro init_library_product(product_name, product_path, dlopen_flags)
    handle_name = Symbol(string(product_name, "_handle"))
    preference_name = string(product_name, "_path")
    path_name = Symbol(preference_name)
    # On musl, this library and its dependencies can't find each other unless we do this first
    preload = @static if VERSION >= v"1.6.0-DEV" && is_musl
        soname = Symbol(product_name, "_soname")
        :(JLLWrappers.musl_preload($(path_name)::String, $(soname), $(dlopen_flags), LIBPATH_list))
    else
        nothing
    end
    return excat(quote
            global $(path_name)
            if $(path_name) === nothing
                $(path_name) = joinpath(artifact_dir, $(product_path))
            end
            # Manually `dlopen()` this right now so that future invocations
            # of `ccall` with its path/SONAME will find this path immediately.
            # dlopen_flags === nothing means to not dlopen the library.
            if $(dlopen_flags) !== nothing
                $(preload)
                global $(handle_name) = dlopen($(path_name)::String, $(dlopen_flags))
            end
            push!(LIBPATH_list, dirname($(path_name)::String))
        end,
        init_new_library_product(product_name, path_name),
    )
end
