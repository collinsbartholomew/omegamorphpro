if(NOT UNIX OR APPLE OR ANDROID)
    return()
endif()

find_program(READELF_EXECUTABLE NAMES readelf REQUIRED)
find_program(QT_DEPLOY_PATCHELF_EXECUTABLE NAMES patchelf REQUIRED)
if(NOT DEFINED CMAKE_INSTALL_PREFIX OR CMAKE_INSTALL_PREFIX STREQUAL ""
    OR CMAKE_INSTALL_PREFIX STREQUAL "/")
    message(FATAL_ERROR
        "Refusing to scrub runtime paths without a non-root install prefix; "
        "a system /lib tree must never be rewritten")
endif()

# qt_generate_deploy_qml_app_script() receives the configured GNUInstallDirs
# values. Use the same values here; the standalone defaults keep this script
# useful in a plain install tree as well. In particular, lib64 and nested
# libexec layouts must not be rewritten as though they were lib and libexec.
foreach(runtime_layout_variable IN ITEMS
    QT_DEPLOY_BIN_DIR
    QT_DEPLOY_LIB_DIR
    QT_DEPLOY_PLUGINS_DIR
    QT_DEPLOY_QML_DIR)
    if(NOT DEFINED ${runtime_layout_variable}
        OR "${${runtime_layout_variable}}" STREQUAL "")
        if(runtime_layout_variable STREQUAL "QT_DEPLOY_BIN_DIR")
            set(${runtime_layout_variable} "libexec")
        elseif(runtime_layout_variable STREQUAL "QT_DEPLOY_LIB_DIR")
            set(${runtime_layout_variable} "lib")
        elseif(runtime_layout_variable STREQUAL "QT_DEPLOY_PLUGINS_DIR")
            set(${runtime_layout_variable} "plugins")
        else()
            set(${runtime_layout_variable} "qml")
        endif()
    endif()
    if(IS_ABSOLUTE "${${runtime_layout_variable}}"
        OR "${${runtime_layout_variable}}" MATCHES "^[A-Za-z]:/"
        OR "${${runtime_layout_variable}}" MATCHES "(^|/)\\.\\.(/|$)")
        message(FATAL_ERROR
            "Refusing non-relocatable runtime directory ${runtime_layout_variable}="
            "${${runtime_layout_variable}}")
    endif()
    cmake_path(NORMAL_PATH ${runtime_layout_variable})
endforeach()

function(omegamorph_parse_runtime_rpaths dynamic_output output_variable)
    # Only RPATH/RUNPATH entries are paths. Matching every bracketed readelf
    # field also matched DT_NEEDED and caused unnecessary rewrites.
    string(REGEX MATCHALL
        "\\(RPATH\\)[^\n]*\\[[^]]*\\]|\\(RUNPATH\\)[^\n]*\\[[^]]*\\]"
        runtime_rpath_lines "${dynamic_output}")
    set(runtime_rpaths)
    foreach(runtime_rpath_line IN LISTS runtime_rpath_lines)
        string(REGEX MATCH "\\[[^]]*\\]" runtime_bracket "${runtime_rpath_line}")
        string(REGEX REPLACE "^\\[" "" runtime_rpath "${runtime_bracket}")
        string(REGEX REPLACE "\\]$" "" runtime_rpath "${runtime_rpath}")
        list(APPEND runtime_rpaths "${runtime_rpath}")
    endforeach()
    set(${output_variable} "${runtime_rpaths}" PARENT_SCOPE)
endfunction()

set(runtime_prefix "${CMAKE_INSTALL_PREFIX}")
set(runtime_candidates)
foreach(runtime_dir IN ITEMS
    "${QT_DEPLOY_BIN_DIR}"
    "${QT_DEPLOY_LIB_DIR}"
    "${QT_DEPLOY_PLUGINS_DIR}"
    "${QT_DEPLOY_QML_DIR}")
    file(GLOB_RECURSE runtime_dir_candidates LIST_DIRECTORIES false
        "${runtime_prefix}/${runtime_dir}/*")
    list(APPEND runtime_candidates ${runtime_dir_candidates})
endforeach()
# Custom layouts may make two deploy roots coincide or nest. Never patch the
# same object twice, and never follow a symlink outside the staged package.
list(REMOVE_DUPLICATES runtime_candidates)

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

    get_filename_component(runtime_object_dir "${runtime_file}" DIRECTORY)
    file(RELATIVE_PATH runtime_lib_relative
        "${runtime_object_dir}" "${runtime_prefix}/${QT_DEPLOY_LIB_DIR}")
    if(runtime_lib_relative STREQUAL "")
        set(runtime_new_rpath "$ORIGIN")
    else()
        set(runtime_new_rpath "$ORIGIN/${runtime_lib_relative}")
    endif()

    omegamorph_parse_runtime_rpaths("${runtime_dynamic}" runtime_rpaths)
    list(LENGTH runtime_rpaths runtime_rpath_count)
    if(runtime_rpath_count EQUAL 0)
        continue()
    endif()
    if(runtime_rpath_count EQUAL 1 AND "${runtime_rpaths}" STREQUAL "${runtime_new_rpath}")
        continue()
    endif()

    execute_process(
        COMMAND "${QT_DEPLOY_PATCHELF_EXECUTABLE}" --set-rpath "${runtime_new_rpath}" "${runtime_file}"
        RESULT_VARIABLE runtime_patch_result
    )
    if(NOT runtime_patch_result EQUAL 0)
        message(FATAL_ERROR "Failed to set relocatable RUNPATH on ${runtime_file}")
    endif()

    execute_process(
        COMMAND "${READELF_EXECUTABLE}" -d "${runtime_file}"
        OUTPUT_VARIABLE runtime_fixed_dynamic
        RESULT_VARIABLE runtime_fixed_readelf_result
        ERROR_QUIET
    )
    if(NOT runtime_fixed_readelf_result EQUAL 0)
        message(FATAL_ERROR "Failed to verify relocatable RUNPATH on ${runtime_file}")
    endif()
    omegamorph_parse_runtime_rpaths("${runtime_fixed_dynamic}" runtime_fixed_rpaths)
    list(LENGTH runtime_fixed_rpaths runtime_fixed_rpath_count)
    if(NOT runtime_fixed_rpath_count EQUAL 1
        OR NOT "${runtime_fixed_rpaths}" STREQUAL "${runtime_new_rpath}")
        message(FATAL_ERROR
            "RUNPATH verification failed for ${runtime_file}: expected "
            "${runtime_new_rpath}, found ${runtime_fixed_rpaths}")
    endif()
endforeach()
