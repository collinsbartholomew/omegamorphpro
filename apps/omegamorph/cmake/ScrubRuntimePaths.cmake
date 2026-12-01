if(NOT UNIX OR APPLE OR ANDROID)
    return()
endif()

find_program(READELF_EXECUTABLE NAMES readelf REQUIRED)
find_program(QT_DEPLOY_PATCHELF_EXECUTABLE NAMES patchelf REQUIRED)

set(runtime_prefix "${CMAKE_INSTALL_PREFIX}")
foreach(runtime_dir IN ITEMS libexec lib plugins qml)
    file(GLOB_RECURSE runtime_candidates LIST_DIRECTORIES false "${runtime_prefix}/${runtime_dir}/*")
    foreach(runtime_file IN LISTS runtime_candidates)
        if(IS_SYMLINK "${runtime_file}")
            continue()
        endif()
        if(NOT runtime_file MATCHES "\\.so(\\..*)?$" AND NOT runtime_file MATCHES "/OmegaMorph$")
            continue()
        endif()

        execute_process(
            COMMAND "${READELF_EXECUTABLE}" -d "${runtime_file}"
            OUTPUT_VARIABLE runtime_dynamic
            RESULT_VARIABLE runtime_readelf_result
            ERROR_QUIET
        )
        if(NOT runtime_readelf_result EQUAL 0)
            continue()
        endif()

        set(runtime_needs_scrub FALSE)
        string(REGEX MATCHALL "\\[[^]]*\\]" runtime_rpath_brackets "${runtime_dynamic}")
        foreach(runtime_bracket IN LISTS runtime_rpath_brackets)
            string(REGEX REPLACE "^\\[" "" runtime_rpath "${runtime_bracket}")
            string(REGEX REPLACE "\\]$" "" runtime_rpath "${runtime_rpath}")
            string(REPLACE ":" ";" runtime_components "${runtime_rpath}")
            foreach(runtime_component IN LISTS runtime_components)
                if(NOT runtime_component MATCHES "^\\$ORIGIN(/|$)")
                    set(runtime_needs_scrub TRUE)
                endif()
            endforeach()
            if(runtime_rpath MATCHES "::" OR runtime_rpath MATCHES ":$")
                set(runtime_needs_scrub TRUE)
            endif()
        endforeach()

        if(NOT runtime_needs_scrub)
            continue()
        endif()

        if(runtime_dir STREQUAL "libexec")
            set(runtime_new_rpath "$ORIGIN/../lib")
        else()
            file(RELATIVE_PATH runtime_lib_relative "${runtime_prefix}/${runtime_dir}" "${runtime_prefix}/lib")
            if(runtime_lib_relative STREQUAL "")
                set(runtime_new_rpath "$ORIGIN")
            else()
                set(runtime_new_rpath "$ORIGIN/${runtime_lib_relative}")
            endif()
        endif()

        execute_process(
            COMMAND "${QT_DEPLOY_PATCHELF_EXECUTABLE}" --set-rpath "${runtime_new_rpath}" "${runtime_file}"
            RESULT_VARIABLE runtime_patch_result
        )
        if(NOT runtime_patch_result EQUAL 0)
            message(FATAL_ERROR "Failed to set relocatable RUNPATH on ${runtime_file}")
        endif()
    endforeach()
endforeach()
