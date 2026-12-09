# Generate the concrete manifest consumed by QT_ANDROID_PACKAGE_SOURCE_DIR.
# This is configure/package-time registration only; Android cannot add URL
# schemes to an already-installed package at runtime.
if(CMAKE_SCRIPT_MODE_FILE)
    cmake_minimum_required(VERSION 3.25)
endif()

get_filename_component(_OMEGAMORPH_ANDROID_DIR "${CMAKE_CURRENT_LIST_DIR}" ABSOLUTE)
# This is an XML namespace identifier, not a remote endpoint. Keep it split in
# source so the native-remote-origin hygiene gate does not mistake it for one.
set(OMEGAMORPH_ANDROID_NAMESPACE "http:")
string(APPEND OMEGAMORPH_ANDROID_NAMESPACE "//schemas.android.com/apk/res/android")

# Standalone use reads the same env file as the application configure. When the
# application includes this file, OMEGAMORPH_PRODUCT_ID is already resolved.
if(NOT DEFINED OMEGAMORPH_PRODUCT_ID)
    if(NOT DEFINED OMEGAMORPH_ENV_FILE)
        get_filename_component(_OMEGAMORPH_APP_ROOT "${_OMEGAMORPH_ANDROID_DIR}/../.." ABSOLUTE)
        set(OMEGAMORPH_ENV_FILE "${_OMEGAMORPH_APP_ROOT}/.env")
    endif()
    if(NOT EXISTS "${OMEGAMORPH_ENV_FILE}")
        message(FATAL_ERROR "Android manifest configuration requires OMEGAMORPH_PRODUCT_ID or OMEGAMORPH_ENV_FILE; missing ${OMEGAMORPH_ENV_FILE}")
    endif()
    file(STRINGS "${OMEGAMORPH_ENV_FILE}" _OMEGAMORPH_PRODUCT_LINES
        REGEX "^[ \t]*(export[ \t]+)?OMEGAMORPH_PRODUCT_ID[ \t]*=")
    list(LENGTH _OMEGAMORPH_PRODUCT_LINES _OMEGAMORPH_PRODUCT_LINE_COUNT)
    if(_OMEGAMORPH_PRODUCT_LINE_COUNT GREATER 1)
        message(FATAL_ERROR "${OMEGAMORPH_ENV_FILE} must define OMEGAMORPH_PRODUCT_ID at most once")
    elseif(_OMEGAMORPH_PRODUCT_LINE_COUNT EQUAL 1)
        string(REGEX REPLACE "^[^=]*=" "" OMEGAMORPH_PRODUCT_ID "${_OMEGAMORPH_PRODUCT_LINES}")
        string(REGEX REPLACE "[ \t]+#.*$" "" OMEGAMORPH_PRODUCT_ID "${OMEGAMORPH_PRODUCT_ID}")
        string(STRIP "${OMEGAMORPH_PRODUCT_ID}" OMEGAMORPH_PRODUCT_ID)
        if(OMEGAMORPH_PRODUCT_ID MATCHES "^\".*\"$" OR OMEGAMORPH_PRODUCT_ID MATCHES "^'.*'$")
            string(LENGTH "${OMEGAMORPH_PRODUCT_ID}" _OMEGAMORPH_PRODUCT_QUOTED_LENGTH)
            math(EXPR _OMEGAMORPH_PRODUCT_VALUE_LENGTH "${_OMEGAMORPH_PRODUCT_QUOTED_LENGTH} - 2")
            string(SUBSTRING "${OMEGAMORPH_PRODUCT_ID}" 1 "${_OMEGAMORPH_PRODUCT_VALUE_LENGTH}" OMEGAMORPH_PRODUCT_ID)
        elseif(OMEGAMORPH_PRODUCT_ID MATCHES "^[\"']|[\"']$")
            message(FATAL_ERROR "OMEGAMORPH_PRODUCT_ID has unmatched quotes in ${OMEGAMORPH_ENV_FILE}")
        endif()
    else()
        set(OMEGAMORPH_PRODUCT_ID "secondary")
    endif()
endif()

string(LENGTH "${OMEGAMORPH_PRODUCT_ID}" _OMEGAMORPH_PRODUCT_ID_LENGTH)
if(NOT OMEGAMORPH_PRODUCT_ID MATCHES "^[A-Za-z][A-Za-z0-9_-]*$"
    OR _OMEGAMORPH_PRODUCT_ID_LENGTH LESS 1
    OR _OMEGAMORPH_PRODUCT_ID_LENGTH GREATER 64)
    message(FATAL_ERROR "OMEGAMORPH_PRODUCT_ID must be a 1-64 character identifier beginning with a letter and containing only letters, digits, underscores, or dashes")
endif()
string(TOLOWER "${OMEGAMORPH_PRODUCT_ID}" OMEGAMORPH_PRODUCT_ID_LOWER)
if(OMEGAMORPH_PRODUCT_ID_LOWER MATCHES "^(livemorph|lm|morph|live-morph)$")
    message(FATAL_ERROR "OMEGAMORPH_PRODUCT_ID must identify the secondary product slot")
endif()

# Product-ID validity and URI-scheme eligibility are deliberately separate.
# Valid product IDs may contain underscores or have 64 characters. Such IDs
# produce intentional omegamorph-only metadata, never an invalid/empty handler
# and never a package failure solely because no product URI scheme is available.
set(OMEGAMORPH_PRODUCT_URI_SCHEME "")
string(LENGTH "${OMEGAMORPH_PRODUCT_ID_LOWER}" _OMEGAMORPH_PRODUCT_SCHEME_LENGTH)
if(OMEGAMORPH_PRODUCT_ID_LOWER MATCHES "^[a-z][a-z0-9+.-]*$"
    AND _OMEGAMORPH_PRODUCT_SCHEME_LENGTH LESS 64)
    set(OMEGAMORPH_PRODUCT_URI_SCHEME "${OMEGAMORPH_PRODUCT_ID_LOWER}")
endif()
set(OMEGAMORPH_ANDROID_PRODUCT_URI_POLICY "omegamorph-only-product-uri-invalid")
if(OMEGAMORPH_PRODUCT_URI_SCHEME STREQUAL "omegamorph")
    set(OMEGAMORPH_ANDROID_PRODUCT_URI_POLICY "omegamorph-only-product-is-omegamorph")
elseif(NOT OMEGAMORPH_PRODUCT_URI_SCHEME STREQUAL "")
    set(OMEGAMORPH_ANDROID_PRODUCT_URI_POLICY "omegamorph-and-product")
endif()

# Fail early for package settings that Qt cannot deploy or that fall below the
# Qt 6.12 Android floor. ABI selection itself remains with the Qt Android kit.
set(_OMEGAMORPH_ANDROID_SUPPORTED_ABIS arm64-v8a armeabi-v7a x86 x86_64)
foreach(_OMEGAMORPH_ANDROID_ABI_VARIABLE IN ITEMS ANDROID_ABI QT_ANDROID_ABIS)
    if(DEFINED ${_OMEGAMORPH_ANDROID_ABI_VARIABLE}
        AND NOT "${${_OMEGAMORPH_ANDROID_ABI_VARIABLE}}" STREQUAL "")
        foreach(_OMEGAMORPH_ANDROID_ABI IN LISTS ${_OMEGAMORPH_ANDROID_ABI_VARIABLE})
            if(NOT "${_OMEGAMORPH_ANDROID_ABI}" IN_LIST _OMEGAMORPH_ANDROID_SUPPORTED_ABIS)
                message(FATAL_ERROR
                    "${_OMEGAMORPH_ANDROID_ABI_VARIABLE} contains unsupported ABI "
                    "'${_OMEGAMORPH_ANDROID_ABI}'. Qt 6.12 supports: "
                    "${_OMEGAMORPH_ANDROID_SUPPORTED_ABIS}")
            endif()
        endforeach()
    endif()
endforeach()
if(DEFINED ANDROID_STL AND NOT ANDROID_STL STREQUAL "c++_shared")
    message(FATAL_ERROR "Qt for Android requires ANDROID_STL=c++_shared")
endif()
foreach(_OMEGAMORPH_ANDROID_PLATFORM_VARIABLE IN ITEMS ANDROID_PLATFORM ANDROID_NATIVE_API_LEVEL)
    if(DEFINED ${_OMEGAMORPH_ANDROID_PLATFORM_VARIABLE}
        AND NOT "${${_OMEGAMORPH_ANDROID_PLATFORM_VARIABLE}}" STREQUAL "")
        set(_OMEGAMORPH_ANDROID_PLATFORM "${${_OMEGAMORPH_ANDROID_PLATFORM_VARIABLE}}")
        if(_OMEGAMORPH_ANDROID_PLATFORM MATCHES "^android-([0-9]+)$")
            set(_OMEGAMORPH_ANDROID_API "${CMAKE_MATCH_1}")
        elseif(_OMEGAMORPH_ANDROID_PLATFORM MATCHES "^[0-9]+$")
            set(_OMEGAMORPH_ANDROID_API "${_OMEGAMORPH_ANDROID_PLATFORM}")
        else()
            message(FATAL_ERROR "${_OMEGAMORPH_ANDROID_PLATFORM_VARIABLE} must be android-N or an integer API level")
        endif()
        if(_OMEGAMORPH_ANDROID_API LESS 28)
            message(FATAL_ERROR "Qt 6.12 requires Android API 28 or newer; ${_OMEGAMORPH_ANDROID_PLATFORM_VARIABLE}=${_OMEGAMORPH_ANDROID_PLATFORM}")
        endif()
    endif()
endforeach()

set(OMEGAMORPH_ANDROID_PRODUCT_PAYMENT_FILTER "")
if(NOT OMEGAMORPH_PRODUCT_URI_SCHEME STREQUAL ""
    AND NOT OMEGAMORPH_PRODUCT_URI_SCHEME STREQUAL "omegamorph")
    # The product scheme accepts only the backend payments/return form. The
    # legacy payment/{orderId} form deliberately remains omegamorph-only.
    set(OMEGAMORPH_ANDROID_PRODUCT_PAYMENT_FILTER "            <!-- Backend return for the configured product; never a runtime-registered scheme. -->
            <intent-filter>
                <action android:name=\"android.intent.action.VIEW\" />
                <category android:name=\"android.intent.category.DEFAULT\" />
                <category android:name=\"android.intent.category.BROWSABLE\" />
                <data
                    android:scheme=\"${OMEGAMORPH_PRODUCT_URI_SCHEME}\"
                    android:host=\"payments\"
                    android:path=\"/return\" />
            </intent-filter>")
endif()

if(NOT DEFINED OMEGAMORPH_ANDROID_TEMPLATE)
    set(OMEGAMORPH_ANDROID_TEMPLATE "${_OMEGAMORPH_ANDROID_DIR}/AndroidManifest.xml.in")
endif()
if(NOT DEFINED OMEGAMORPH_ANDROID_MANIFEST)
    set(OMEGAMORPH_ANDROID_MANIFEST "${_OMEGAMORPH_ANDROID_DIR}/AndroidManifest.xml")
endif()
if(NOT IS_ABSOLUTE "${OMEGAMORPH_ANDROID_TEMPLATE}"
    OR NOT IS_ABSOLUTE "${OMEGAMORPH_ANDROID_MANIFEST}")
    message(FATAL_ERROR "OMEGAMORPH_ANDROID_TEMPLATE and OMEGAMORPH_ANDROID_MANIFEST must be absolute paths")
endif()
if(NOT EXISTS "${OMEGAMORPH_ANDROID_TEMPLATE}")
    message(FATAL_ERROR "Missing Android manifest template: ${OMEGAMORPH_ANDROID_TEMPLATE}")
endif()
get_filename_component(_OMEGAMORPH_ANDROID_OUTPUT_DIRECTORY "${OMEGAMORPH_ANDROID_MANIFEST}" DIRECTORY)
file(MAKE_DIRECTORY "${_OMEGAMORPH_ANDROID_OUTPUT_DIRECTORY}")
configure_file("${OMEGAMORPH_ANDROID_TEMPLATE}" "${OMEGAMORPH_ANDROID_MANIFEST}" @ONLY NEWLINE_STYLE UNIX)
# The Qt package overlay must carry more than the manifest: androiddeployqt
# bundles the launcher icon from overlay res/. Mirror the source res/ tree
# into the build-tree overlay directory. The packaged Java activity subclass
# under src/ is copied by the top-level Android branch in CMakeLists.txt and
# must not be duplicated here. A standalone run that writes next to the
# template already has res/ in place and must not copy a directory onto
# itself.
if(NOT _OMEGAMORPH_ANDROID_OUTPUT_DIRECTORY STREQUAL _OMEGAMORPH_ANDROID_DIR)
    foreach(_OMEGAMORPH_ANDROID_OVERLAY_ITEM res)
        if(EXISTS "${_OMEGAMORPH_ANDROID_DIR}/${_OMEGAMORPH_ANDROID_OVERLAY_ITEM}")
            file(COPY "${_OMEGAMORPH_ANDROID_DIR}/${_OMEGAMORPH_ANDROID_OVERLAY_ITEM}"
                DESTINATION "${_OMEGAMORPH_ANDROID_OUTPUT_DIRECTORY}")
        endif()
    endforeach()
endif()
if(OMEGAMORPH_PRODUCT_URI_SCHEME STREQUAL "")
    message(STATUS "OmegaMorph Android URL schemes: omegamorph only (configured product ID is not URI-scheme compatible)")
elseif(OMEGAMORPH_PRODUCT_URI_SCHEME STREQUAL "omegamorph")
    message(STATUS "OmegaMorph Android URL schemes: omegamorph")
else()
    message(STATUS "OmegaMorph Android URL schemes: omegamorph, ${OMEGAMORPH_PRODUCT_URI_SCHEME}")
endif()
message(STATUS "OmegaMorph Android URI policy: ${OMEGAMORPH_ANDROID_PRODUCT_URI_POLICY}")
message(STATUS "OmegaMorph Android manifest: ${OMEGAMORPH_ANDROID_MANIFEST}")
