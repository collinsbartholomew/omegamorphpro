cmake_minimum_required(VERSION 3.25)

foreach(required_variable IN ITEMS
    OMEGAMORPH_SOURCE_DIR
    OMEGAMORPH_TEST_ROOT
    OMEGAMORPH_QT6_DIR)
    if(NOT DEFINED ${required_variable} OR "${${required_variable}}" STREQUAL "")
        message(FATAL_ERROR "${required_variable} is required")
    endif()
endforeach()
if(NOT IS_ABSOLUTE "${OMEGAMORPH_TEST_ROOT}"
    OR OMEGAMORPH_TEST_ROOT STREQUAL "/"
    OR OMEGAMORPH_TEST_ROOT STREQUAL "${OMEGAMORPH_SOURCE_DIR}")
    message(FATAL_ERROR "Refusing an unsafe regression build root: ${OMEGAMORPH_TEST_ROOT}")
endif()
file(MAKE_DIRECTORY "${OMEGAMORPH_TEST_ROOT}")
set(OMEGAMORPH_REGRESSION_COUNT 0)

function(omegamorph_regression_failure name output)
    string(LENGTH "${output}" output_length)
    if(output_length GREATER 5000)
        math(EXPR output_offset "${output_length} - 5000")
        string(SUBSTRING "${output}" ${output_offset} -1 output)
    endif()
    message(FATAL_ERROR
        "Configure regression '${name}' failed. Log: "
        "${OMEGAMORPH_TEST_ROOT}/${name}/configure.log\n${output}")
endfunction()

function(omegamorph_run_configure name product_id expect_success)
    set(case_dir "${OMEGAMORPH_TEST_ROOT}/${name}")
    set(case_build "${case_dir}/build")
    file(REMOVE_RECURSE "${case_dir}")
    file(MAKE_DIRECTORY "${case_dir}")
    set(case_env "${case_dir}/test.env")
    file(WRITE "${case_env}"
        "OMEGAMORPH_API_URL=http://127.0.0.1:3874\n"
        "OMEGAMORPH_PRODUCT_ID=${product_id}\n"
        "OMEGAMORPH_ENABLE_RTC=0\n"
        "OMEGAMORPH_UPDATE_HOSTS=\n")
    execute_process(
        COMMAND "${CMAKE_COMMAND}"
            -S "${OMEGAMORPH_SOURCE_DIR}"
            -B "${case_build}"
            -G Ninja
            -DBUILD_TESTING=OFF
            "-DOMEGAMORPH_ENV_FILE=${case_env}"
            -DOMEGAMORPH_ENABLE_DECART_SDK=OFF
            -DOMEGAMORPH_ENABLE_STREAM_SERVER=OFF
            -DOMEGAMORPH_ENABLE_CPACK=ON
            "-DQt6_DIR=${OMEGAMORPH_QT6_DIR}"
            ${ARGN}
        RESULT_VARIABLE configure_result
        OUTPUT_VARIABLE configure_output
        ERROR_VARIABLE configure_error
        TIMEOUT 90)
    set(configure_log "${configure_output}${configure_error}")
    file(WRITE "${case_dir}/configure.log" "${configure_log}")
    if(expect_success AND NOT configure_result EQUAL 0)
        omegamorph_regression_failure("${name} (unexpected rejection)" "${configure_log}")
    elseif(NOT expect_success AND configure_result EQUAL 0)
        omegamorph_regression_failure("${name} (invalid input accepted)" "${configure_log}")
    elseif(NOT expect_success
        AND NOT configure_log MATCHES "OMEGAMORPH_PRODUCT_ID must (be a 1-64 character identifier|identify the secondary product slot)")
        omegamorph_regression_failure("${name} (failed for an unrelated reason)" "${configure_log}")
    endif()
    set(OMEGAMORPH_REGRESSION_COUNT
        "${OMEGAMORPH_REGRESSION_COUNT}" PARENT_SCOPE)
endfunction()

function(omegamorph_expect_desktop name expected_line)
    set(desktop_file
        "${OMEGAMORPH_TEST_ROOT}/${name}/build/omegamorph-install.desktop")
    if(NOT EXISTS "${desktop_file}")
        message(FATAL_ERROR "${name}: generated install desktop file is missing: ${desktop_file}")
    endif()
    file(STRINGS "${desktop_file}" mime_lines REGEX "^MimeType=")
    list(LENGTH mime_lines mime_line_count)
    # file(STRINGS) escapes semicolons to keep each source line in one list item.
    string(REPLACE "\\;" ";" mime_lines "${mime_lines}")
    if(NOT mime_line_count EQUAL 1 OR NOT "${mime_lines}" STREQUAL "${expected_line}")
        file(READ "${desktop_file}" desktop_contents)
        message(FATAL_ERROR
            "${name}: expected '${expected_line}', found '${mime_lines}'\n${desktop_contents}")
    endif()
    file(READ "${desktop_file}" desktop_contents)
    if(desktop_contents MATCHES "@OMEGAMORPH_MIMETYPE@")
        message(FATAL_ERROR "${name}: unresolved desktop MIME template placeholder")
    endif()
endfunction()

function(omegamorph_valid_product_case name product_id expected_line)
    omegamorph_run_configure("${name}" "${product_id}" TRUE ${ARGN})
    math(EXPR OMEGAMORPH_REGRESSION_COUNT "${OMEGAMORPH_REGRESSION_COUNT} + 1")
    set(OMEGAMORPH_REGRESSION_COUNT "${OMEGAMORPH_REGRESSION_COUNT}" PARENT_SCOPE)
    omegamorph_expect_desktop("${name}" "${expected_line}")
    message(STATUS "PASS configure case: ${name}")
endfunction()

function(omegamorph_invalid_product_case name product_id)
    omegamorph_run_configure("${name}" "${product_id}" FALSE)
    math(EXPR OMEGAMORPH_REGRESSION_COUNT "${OMEGAMORPH_REGRESSION_COUNT} + 1")
    set(OMEGAMORPH_REGRESSION_COUNT "${OMEGAMORPH_REGRESSION_COUNT}" PARENT_SCOPE)
    message(STATUS "PASS configure rejection: ${name}")
endfunction()

set(native_only "MimeType=x-scheme-handler/omegamorph;")
omegamorph_valid_product_case(default-secondary secondary
    "MimeType=x-scheme-handler/omegamorph;x-scheme-handler/secondary;")
omegamorph_valid_product_case(duplicate-native OmegaMorph "${native_only}")
omegamorph_valid_product_case(underscore-not-a-scheme secondary_slot "${native_only}")
omegamorph_valid_product_case(lowercase-scheme MiXeD-42
    "MimeType=x-scheme-handler/omegamorph;x-scheme-handler/mixed-42;")
omegamorph_valid_product_case(single-letter A
    "MimeType=x-scheme-handler/omegamorph;x-scheme-handler/a;")
omegamorph_valid_product_case(cmake-false-literal OFF
    "MimeType=x-scheme-handler/omegamorph;x-scheme-handler/off;")

string(REPEAT "b" 63 product_id_64_suffix)
set(product_id_64 "A${product_id_64_suffix}")
string(TOLOWER "${product_id_64}" product_id_64_scheme)
omegamorph_valid_product_case(length-64 "${product_id_64}" "${native_only}")

string(REPEAT "b" 64 product_id_65_suffix)
omegamorph_invalid_product_case(length-65 "A${product_id_65_suffix}")
omegamorph_invalid_product_case(digit-first 1secondary)
omegamorph_invalid_product_case(underscore-first _secondary)
omegamorph_invalid_product_case(empty-product "")
omegamorph_invalid_product_case(primary-product LiveMorph)

omegamorph_valid_product_case(custom-install-layout secondary
    "MimeType=x-scheme-handler/omegamorph;x-scheme-handler/secondary;"
    -DCMAKE_INSTALL_BINDIR=bin/omega
    -DCMAKE_INSTALL_LIBDIR=lib64
    -DCMAKE_INSTALL_LIBEXECDIR=libexec/omega
    -DCMAKE_INSTALL_DATADIR=share)
set(custom_build "${OMEGAMORPH_TEST_ROOT}/custom-install-layout/build")
file(READ "${custom_build}/omegamorph-install-launcher.sh" custom_launcher)
foreach(expected_launcher_text IN ITEMS
    "OMEGAMORPH_LIBDIR='lib64'"
    "OMEGAMORPH_LIBEXECDIR='libexec/omega'")
    string(FIND "${custom_launcher}" "${expected_launcher_text}" launcher_text_position)
    if(launcher_text_position EQUAL -1)
        message(FATAL_ERROR "custom-install-layout: launcher lacks '${expected_launcher_text}'")
    endif()
endforeach()
file(READ "${custom_build}/omegamorph-install-qt.conf" custom_qt_conf)
foreach(expected_qt_conf_text IN ITEMS "Prefix=../.." "Libraries=lib64")
    string(FIND "${custom_qt_conf}" "${expected_qt_conf_text}" qt_conf_text_position)
    if(qt_conf_text_position EQUAL -1)
        message(FATAL_ERROR "custom-install-layout: qt.conf lacks '${expected_qt_conf_text}'")
    endif()
endforeach()
file(READ "${custom_build}/build.ninja" custom_ninja)
if(NOT custom_ninja MATCHES "Qt6Widgets")
    message(FATAL_ERROR
        "custom-install-layout: application link graph does not contain Qt Widgets "
        "for the unguarded QApplication entry point")
endif()
file(READ "${custom_build}/.qt/QtDeploySupport.cmake" native_deploy_contents)
if(NOT native_deploy_contents MATCHES "set\\(__QT_DEPLOY_USE_PATCHELF \"ON\"\\)"
    OR native_deploy_contents MATCHES "set\\(__QT_DEPLOY_PATCHELF_EXECUTABLE \"(patchelf|)\"\\)")
    message(FATAL_ERROR
        "custom-install-layout: native deployment did not capture an absolute patchelf executable")
endif()

# Setting an explicit target system is a configure-only cross-compilation probe;
# it does not execute or claim a second native platform. Generic-Unix deployment
# is disabled for this probe, so patchelf must not become a configure dependency.
set(cross_toolchain "${OMEGAMORPH_TEST_ROOT}/cross-linux-toolchain.cmake")
file(WRITE "${cross_toolchain}" "set(CMAKE_SYSTEM_NAME Linux)\n")
omegamorph_valid_product_case(cross-no-patchelf secondary
    "MimeType=x-scheme-handler/omegamorph;x-scheme-handler/secondary;"
    "-DCMAKE_TOOLCHAIN_FILE=${cross_toolchain}"
    -DOMEGAMORPH_ENABLE_CPACK=OFF)
set(cross_deploy_support "${OMEGAMORPH_TEST_ROOT}/cross-no-patchelf/build/.qt/QtDeploySupport.cmake")
if(NOT EXISTS "${cross_deploy_support}")
    message(FATAL_ERROR "cross-no-patchelf: Qt deployment support file was not generated")
endif()
file(READ "${cross_deploy_support}" cross_deploy_contents)
if(cross_deploy_contents MATCHES "set\\(__QT_DEPLOY_USE_PATCHELF \"ON\"\\)")
    message(FATAL_ERROR "cross-no-patchelf: patchelf was enabled in a cross-compiling generic-Unix scope")
endif()

include("${OMEGAMORPH_SOURCE_DIR}/cmake/ConfigureMacOSInfoPlist.cmake")
function(omegamorph_check_macos_plist name product_id product_scheme)
    string(LENGTH "${product_id}" OMEGAMORPH_PRODUCT_ID_LENGTH)
    set(OMEGAMORPH_PRODUCT_ID "${product_id}")
    set(OMEGAMORPH_PRODUCT_URI_SCHEME "${product_scheme}")
    set(case_dir "${OMEGAMORPH_TEST_ROOT}/macos-${name}")
    file(REMOVE_RECURSE "${case_dir}")
    file(MAKE_DIRECTORY "${case_dir}")
    omegamorph_configure_macos_info_plist(
        "${OMEGAMORPH_SOURCE_DIR}" "${case_dir}" generated_plist)
    file(READ "${generated_plist}" plist_contents)
    foreach(expected_text IN ITEMS
        "<key>OmegaMorphProductIdentifier</key>"
        "    <string>${product_id}</string>"
        "\${MACOSX_BUNDLE_BUNDLE_NAME}")
        string(FIND "${plist_contents}" "${expected_text}" expected_position)
        if(expected_position EQUAL -1)
            message(FATAL_ERROR "macos-${name}: generated plist lacks '${expected_text}'")
        endif()
    endforeach()
    if(plist_contents MATCHES "\\$\\{OMEGAMORPH_PRODUCT_ID\\}")
        message(FATAL_ERROR "macos-${name}: raw product placeholder was installed")
    endif()
    if("${product_scheme}" STREQUAL ""
        OR product_scheme STREQUAL "omegamorph"
        OR OMEGAMORPH_PRODUCT_ID_LENGTH GREATER 63)
        string(REGEX MATCHALL "<string>omegamorph</string>" native_schemes "${plist_contents}")
        list(LENGTH native_schemes native_scheme_count)
        if(NOT native_scheme_count EQUAL 1)
            message(FATAL_ERROR "macos-${name}: expected exactly one native URL scheme")
        endif()
        if(NOT "${product_scheme}" STREQUAL ""
            AND NOT product_scheme STREQUAL "omegamorph")
            string(FIND "${plist_contents}"
                "                <string>${product_scheme}</string>" unexpected_product_scheme_position)
            if(NOT unexpected_product_scheme_position EQUAL -1)
                message(FATAL_ERROR "macos-${name}: URI-invalid product scheme was emitted")
            endif()
        endif()
    else()
        string(FIND "${plist_contents}"
            "                <string>${product_scheme}</string>" product_scheme_position)
        if(product_scheme_position EQUAL -1)
            message(FATAL_ERROR "macos-${name}: validated product URL scheme is missing")
        endif()
    endif()
    message(STATUS "PASS macOS plist generation: ${name}")
endfunction()
omegamorph_check_macos_plist(mixed-case MiXeD-42 mixed-42)
omegamorph_check_macos_plist(duplicate-native OmegaMorph omegamorph)
omegamorph_check_macos_plist(cmake-false-literal OFF off)
omegamorph_check_macos_plist(uri-underscore secondary_slot "")
string(SUBSTRING "${product_id_64}" 0 63 product_id_63)
string(TOLOWER "${product_id_63}" product_id_63_scheme)
omegamorph_check_macos_plist(length-63 "${product_id_63}" "${product_id_63_scheme}")
omegamorph_check_macos_plist(length-64 "${product_id_64}" "${product_id_64_scheme}")

set(invalid_macos_script "${OMEGAMORPH_TEST_ROOT}/invalid-macos-product.cmake")
file(WRITE "${invalid_macos_script}"
    "set(OMEGAMORPH_PRODUCT_ID \"bad slot\")\n"
    "set(OMEGAMORPH_PRODUCT_ID_LENGTH 8)\n"
    "set(OMEGAMORPH_PRODUCT_URI_SCHEME \"\")\n"
    "include([[${OMEGAMORPH_SOURCE_DIR}/cmake/ConfigureMacOSInfoPlist.cmake]])\n"
    "file(MAKE_DIRECTORY [[${OMEGAMORPH_TEST_ROOT}/macos-invalid]])\n"
    "omegamorph_configure_macos_info_plist([[${OMEGAMORPH_SOURCE_DIR}]] "
        "[[${OMEGAMORPH_TEST_ROOT}/macos-invalid]] ignored)\n")
execute_process(COMMAND "${CMAKE_COMMAND}" -P "${invalid_macos_script}"
    RESULT_VARIABLE invalid_macos_result
    OUTPUT_VARIABLE invalid_macos_output
    ERROR_VARIABLE invalid_macos_error
    TIMEOUT 30)
if(invalid_macos_result EQUAL 0
    OR NOT "${invalid_macos_output}${invalid_macos_error}" MATCHES
        "OMEGAMORPH_PRODUCT_ID must be a 1-64 character identifier")
    message(FATAL_ERROR
        "macOS malformed product was not rejected honestly: "
        "${invalid_macos_output}${invalid_macos_error}")
endif()
message(STATUS "PASS macOS plist rejection: malformed product")

function(omegamorph_ios_asset_configure_case name source_root expect_success)
    set(case_dir "${OMEGAMORPH_TEST_ROOT}/ios-assets-${name}")
    file(REMOVE_RECURSE "${case_dir}")
    file(MAKE_DIRECTORY "${case_dir}")
    file(WRITE "${case_dir}/probe.cpp" "int omegamorph_ios_probe() { return 0; }\n")
    file(WRITE "${case_dir}/CMakeLists.txt" [=[cmake_minimum_required(VERSION 3.25)
project(OmegaMorphIOSAssetProbe LANGUAGES CXX)
if(NOT DEFINED OMEGAMORPH_SOURCE_DIR OR NOT DEFINED OMEGAMORPH_IOS_HELPER)
    message(FATAL_ERROR "Probe source and helper paths are required")
endif()
include("${OMEGAMORPH_IOS_HELPER}")
add_library(ios_probe STATIC probe.cpp)
omegamorph_target_ios_assets(ios_probe "${OMEGAMORPH_SOURCE_DIR}")
get_target_property(probe_sources ios_probe SOURCES)
list(FIND probe_sources "${OMEGAMORPH_IOS_ASSET_CATALOG}" asset_source_index)
if(asset_source_index EQUAL -1)
    message(FATAL_ERROR "Asset catalog is absent from target SOURCES")
endif()
get_source_file_property(asset_location "${OMEGAMORPH_IOS_ASSET_CATALOG}" MACOSX_PACKAGE_LOCATION)
if(NOT asset_location STREQUAL "Resources")
    message(FATAL_ERROR "Asset catalog MACOSX_PACKAGE_LOCATION is not Resources")
endif()
get_target_property(app_icon_name ios_probe XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME)
if(NOT app_icon_name STREQUAL "AppIcon")
    message(FATAL_ERROR "Xcode AppIcon compilation attribute is missing")
endif()
]=])
    execute_process(
        COMMAND "${CMAKE_COMMAND}"
            -S "${case_dir}"
            -B "${case_dir}/build"
            -G Ninja
            "-DOMEGAMORPH_SOURCE_DIR=${source_root}"
            "-DOMEGAMORPH_IOS_HELPER=${OMEGAMORPH_SOURCE_DIR}/cmake/ConfigureIOSAssets.cmake"
        RESULT_VARIABLE ios_probe_result
        OUTPUT_VARIABLE ios_probe_output
        ERROR_VARIABLE ios_probe_error
        TIMEOUT 60)
    set(ios_probe_log "${ios_probe_output}${ios_probe_error}")
    file(WRITE "${case_dir}/configure.log" "${ios_probe_log}")
    if(expect_success AND ios_probe_result EQUAL 0)
        file(READ "${case_dir}/build/build.ninja" ios_probe_ninja)
        if(ios_probe_ninja MATCHES "xcrun|actool")
            message(FATAL_ERROR
                "iOS asset probe '${name}' introduced a host-side Apple tool dependency")
        endif()
    endif()
    if(expect_success AND NOT ios_probe_result EQUAL 0)
        message(FATAL_ERROR "iOS asset probe '${name}' was rejected:\n${ios_probe_log}")
    elseif(NOT expect_success AND ios_probe_result EQUAL 0)
        message(FATAL_ERROR "iOS asset probe '${name}' unexpectedly accepted a missing catalog")
    elseif(NOT expect_success AND NOT ios_probe_log MATCHES "iOS asset catalog is missing")
        message(FATAL_ERROR "iOS asset probe '${name}' failed for an unrelated reason:\n${ios_probe_log}")
    endif()
    message(STATUS "PASS iOS asset configure case: ${name}")
endfunction()
omegamorph_ios_asset_configure_case(present "${OMEGAMORPH_SOURCE_DIR}" TRUE)
omegamorph_ios_asset_configure_case(missing-catalog
    "${OMEGAMORPH_TEST_ROOT}/ios-source-without-catalog" FALSE)

message(STATUS "PASS: ${OMEGAMORPH_REGRESSION_COUNT} configure regression cases")
message(STATUS "PASS: 7 macOS plist static regression cases")
message(STATUS "PASS: 2 iOS asset configure/static regression cases")
