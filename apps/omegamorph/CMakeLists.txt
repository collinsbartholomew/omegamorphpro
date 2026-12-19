cmake_minimum_required(VERSION 3.25)
project(OmegaMorph VERSION 1.0.0 LANGUAGES CXX)

if(POLICY CMP0135)
    # Ensure changed URL dependencies rebuild from freshly extracted timestamps,
    # including in dependency scopes that call cmake_minimum_required().
    set(CMAKE_POLICY_DEFAULT_CMP0135 NEW)
    cmake_policy(SET CMP0135 NEW)
endif()
if(POLICY QTP0004)
    cmake_policy(SET QTP0004 NEW)
endif()
if(POLICY QTP0007)
    # Preserve paths containing spaces in generated Qt deployment scripts.
    cmake_policy(SET QTP0007 NEW)
endif()

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
set(CMAKE_AUTOUIC OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")

set(OMEGAMORPH_ENV_FILE "${CMAKE_CURRENT_SOURCE_DIR}/.env" CACHE FILEPATH "OmegaMorph frontend environment file")
if(NOT EXISTS "${OMEGAMORPH_ENV_FILE}")
    message(FATAL_ERROR "Missing frontend env file: ${OMEGAMORPH_ENV_FILE}. Copy .env.example to .env and set OMEGAMORPH_API_URL before compiling.")
endif()

function(omegamorph_env_value name required default_value output_variable)
    file(STRINGS "${OMEGAMORPH_ENV_FILE}" matching_lines REGEX "^[ \t]*(export[ \t]+)?${name}[ \t]*=")
    list(LENGTH matching_lines line_count)
    if(line_count GREATER 1)
        message(FATAL_ERROR "${OMEGAMORPH_ENV_FILE} must define ${name} at most once")
    elseif(line_count EQUAL 1)
        string(REGEX REPLACE "^[^=]*=" "" value "${matching_lines}")
        string(REGEX REPLACE "[ \t]+#.*$" "" value "${value}")
        string(STRIP "${value}" value)
        if(value MATCHES "^\".*\"$" OR value MATCHES "^'.*'$")
            string(LENGTH "${value}" value_length)
            math(EXPR value_length "${value_length} - 2")
            string(SUBSTRING "${value}" 1 "${value_length}" value)
        elseif(value MATCHES "^[\"']|[\"']$")
            message(FATAL_ERROR "${name} has unmatched quotes in ${OMEGAMORPH_ENV_FILE}")
        endif()
    elseif(required)
        message(FATAL_ERROR "${OMEGAMORPH_ENV_FILE} must define ${name}")
    else()
        set(value "${default_value}")
    endif()
    set(${output_variable} "${value}" PARENT_SCOPE)
endfunction()

omegamorph_env_value(OMEGAMORPH_API_URL TRUE "" OMEGAMORPH_API_BASE_URL)
omegamorph_env_value(OMEGAMORPH_PRODUCT_ID FALSE "secondary" OMEGAMORPH_PRODUCT_ID)
omegamorph_env_value(OMEGAMORPH_ENABLE_RTC FALSE "1" OMEGAMORPH_ENABLE_RTC)
omegamorph_env_value(OMEGAMORPH_UPDATE_HOSTS FALSE "" OMEGAMORPH_UPDATE_HOSTS)

# NOTE: there is deliberately NO Flutterwave encryption key in this build.
# Card encryption is a backend concern: the merchant key lives only in the
# server environment (FLUTTERWAVE_ENCRYPTION_KEY in backend/.env) and the card
# rail is offered only when the backend advertises the "flutterwave" provider.
# Shipping any key material in a client binary is never acceptable.

if(OMEGAMORPH_API_BASE_URL STREQUAL ""
    OR NOT OMEGAMORPH_API_BASE_URL MATCHES "^https?://([A-Za-z0-9.-]+|\\[[0-9A-Fa-f:.]+\\])(:[0-9]+)?/?$"
    OR OMEGAMORPH_API_BASE_URL MATCHES "[\"'\\\\;]")
    message(FATAL_ERROR "OMEGAMORPH_API_URL must be an absolute HTTP(S) API origin with no credentials, non-root path, query, fragment, or trailing whitespace")
endif()

string(REGEX REPLACE "/$" "" OMEGAMORPH_API_BASE_URL "${OMEGAMORPH_API_BASE_URL}")
string(REGEX REPLACE "^https?://" "" OMEGAMORPH_API_AUTHORITY "${OMEGAMORPH_API_BASE_URL}")
if(OMEGAMORPH_API_BASE_URL MATCHES "^http://")
    set(OMEGAMORPH_API_IS_HTTP TRUE)
else()
    set(OMEGAMORPH_API_IS_HTTP FALSE)
endif()

if(OMEGAMORPH_API_AUTHORITY MATCHES "^\\[([0-9A-Fa-f:.]+)\\]")
    set(OMEGAMORPH_API_HOST "${CMAKE_MATCH_1}")
    set(OMEGAMORPH_API_IPV6 "${CMAKE_MATCH_1}")
    if(OMEGAMORPH_API_IPV6 MATCHES ":::")
        message(FATAL_ERROR "OMEGAMORPH_API_URL contains an invalid IPv6 host")
    endif()
    string(REGEX REPLACE "[^:]" "" OMEGAMORPH_API_IPV6_COLONS "${OMEGAMORPH_API_IPV6}")
    string(LENGTH "${OMEGAMORPH_API_IPV6_COLONS}" OMEGAMORPH_API_IPV6_COLON_COUNT)
    if(OMEGAMORPH_API_IPV6_COLON_COUNT EQUAL 0 OR OMEGAMORPH_API_IPV6_COLON_COUNT GREATER 7)
        message(FATAL_ERROR "OMEGAMORPH_API_URL contains an invalid IPv6 host")
    endif()
    if(OMEGAMORPH_API_IPV6_COLON_COUNT LESS 7 AND NOT OMEGAMORPH_API_IPV6 MATCHES "::")
        message(FATAL_ERROR "OMEGAMORPH_API_URL contains an invalid IPv6 host")
    endif()
else()
    string(REGEX REPLACE ":[0-9]+$" "" OMEGAMORPH_API_HOST "${OMEGAMORPH_API_AUTHORITY}")
endif()

if(OMEGAMORPH_API_AUTHORITY MATCHES ":([0-9]+)$")
    set(OMEGAMORPH_API_PORT "${CMAKE_MATCH_1}")
    if(OMEGAMORPH_API_PORT EQUAL 0 OR OMEGAMORPH_API_PORT GREATER 65535)
        message(FATAL_ERROR "OMEGAMORPH_API_URL port must be between 1 and 65535")
    endif()
endif()
if(OMEGAMORPH_API_HOST MATCHES "(^\\.|\\.$|\\.\\.)")
    message(FATAL_ERROR "OMEGAMORPH_API_URL contains an invalid hostname")
endif()

string(TOLOWER "${OMEGAMORPH_API_HOST}" OMEGAMORPH_API_HOST_LOWER)
if(OMEGAMORPH_API_IS_HTTP
    AND NOT OMEGAMORPH_API_HOST_LOWER STREQUAL "localhost"
    AND NOT OMEGAMORPH_API_HOST_LOWER STREQUAL "127.0.0.1"
    AND NOT OMEGAMORPH_API_HOST_LOWER STREQUAL "::1")
    message(FATAL_ERROR "OMEGAMORPH_API_URL requires HTTPS except for loopback development origins")
endif()

string(LENGTH "${OMEGAMORPH_PRODUCT_ID}" OMEGAMORPH_PRODUCT_ID_LENGTH)
if(NOT OMEGAMORPH_PRODUCT_ID MATCHES "^[A-Za-z][A-Za-z0-9_-]*$"
    OR OMEGAMORPH_PRODUCT_ID_LENGTH LESS 1
    OR OMEGAMORPH_PRODUCT_ID_LENGTH GREATER 64)
    message(FATAL_ERROR "OMEGAMORPH_PRODUCT_ID must be a 1-64 character identifier beginning with a letter and containing only letters, digits, underscores, or dashes")
endif()
string(TOLOWER "${OMEGAMORPH_PRODUCT_ID}" OMEGAMORPH_PRODUCT_ID_LOWER)
if(OMEGAMORPH_PRODUCT_ID_LOWER MATCHES "^(livemorph|lm|morph|live-morph)$")
    message(FATAL_ERROR "OMEGAMORPH_PRODUCT_ID must identify the secondary product slot")
endif()

# Product identifiers also permit underscores, which URI schemes do not. Only
# advertise a product scheme when the complete lowercase identifier is valid;
# the native omegamorph scheme remains available in every desktop package.
set(OMEGAMORPH_PRODUCT_URI_SCHEME "")
if(OMEGAMORPH_PRODUCT_ID_LOWER MATCHES "^[a-z][a-z0-9+.-]*$"
    AND OMEGAMORPH_PRODUCT_ID_LENGTH LESS 64)
    set(OMEGAMORPH_PRODUCT_URI_SCHEME "${OMEGAMORPH_PRODUCT_ID_LOWER}")
endif()

string(LENGTH "${OMEGAMORPH_UPDATE_HOSTS}" OMEGAMORPH_UPDATE_HOSTS_LENGTH)
if(OMEGAMORPH_UPDATE_HOSTS_LENGTH GREATER 2048
    OR "${OMEGAMORPH_UPDATE_HOSTS}" MATCHES "[\"'\\\\;$<>]")
    message(FATAL_ERROR "OMEGAMORPH_UPDATE_HOSTS must be a comma-separated host allowlist without quotes or CMake syntax")
endif()

string(TOUPPER "${OMEGAMORPH_ENABLE_RTC}" OMEGAMORPH_ENABLE_RTC_NORMALIZED)
if(OMEGAMORPH_ENABLE_RTC_NORMALIZED MATCHES "^(1|ON|TRUE|YES)$")
    set(OMEGAMORPH_ENABLE_RTC ON)
elseif(OMEGAMORPH_ENABLE_RTC_NORMALIZED MATCHES "^(0|OFF|FALSE|NO)$")
    set(OMEGAMORPH_ENABLE_RTC OFF)
else()
    message(FATAL_ERROR "OMEGAMORPH_ENABLE_RTC must be a boolean value")
endif()

set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${OMEGAMORPH_ENV_FILE}")
message(STATUS "OmegaMorph API env file: ${OMEGAMORPH_ENV_FILE}")
message(STATUS "OmegaMorph API base URL: ${OMEGAMORPH_API_BASE_URL}")
message(STATUS "OmegaMorph product id: ${OMEGAMORPH_PRODUCT_ID}")
message(STATUS "OmegaMorph RTC enabled: ${OMEGAMORPH_ENABLE_RTC}")

include(CTest)
option(OMEGAMORPH_WARNINGS_AS_ERRORS "Treat OmegaMorph compiler warnings as errors" ON)
if(ANDROID OR IOS)
    set(OMEGAMORPH_STREAM_SERVER_DEFAULT OFF)
else()
    set(OMEGAMORPH_STREAM_SERVER_DEFAULT ON)
endif()
option(OMEGAMORPH_ENABLE_STREAM_SERVER "Enable native OBS and MJPEG output" ${OMEGAMORPH_STREAM_SERVER_DEFAULT})
option(OMEGAMORPH_ENABLE_RECORDING "Enable native recording controls" OFF)
option(OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS "Enable native global shortcuts" OFF)
option(OMEGAMORPH_ENABLE_CPACK "Enable desktop install-tree packages through CPack" OFF)
option(OMEGAMORPH_ENABLE_ASAN "Instrument OmegaMorph with AddressSanitizer" OFF)
option(OMEGAMORPH_ENABLE_UBSAN "Instrument OmegaMorph with UndefinedBehaviorSanitizer" OFF)
option(OMEGAMORPH_ENABLE_LSAN "Instrument OmegaMorph with standalone LeakSanitizer" OFF)

set(OMEGAMORPH_ACTIVE_SANITIZERS)
if(OMEGAMORPH_ENABLE_ASAN)
    list(APPEND OMEGAMORPH_ACTIVE_SANITIZERS address)
endif()
if(OMEGAMORPH_ENABLE_UBSAN)
    list(APPEND OMEGAMORPH_ACTIVE_SANITIZERS undefined)
endif()
if(OMEGAMORPH_ENABLE_LSAN)
    if(OMEGAMORPH_ENABLE_ASAN)
        # ASan already includes LSan on supported targets; adding both sanitizer
        # names is rejected by some Clang versions.
        message(STATUS "OmegaMorph LSan: using ASan's integrated leak detection where supported")
    else()
        list(APPEND OMEGAMORPH_ACTIVE_SANITIZERS leak)
    endif()
endif()
if(OMEGAMORPH_ACTIVE_SANITIZERS)
    if(MSVC OR NOT CMAKE_CXX_COMPILER_ID MATCHES "^(GNU|Clang|AppleClang)$")
        message(FATAL_ERROR
            "OmegaMorph ASan/UBSan/LSan options require GNU-style Clang or GCC flags; "
            "disable the sanitizers for compiler '${CMAKE_CXX_COMPILER_ID}'.")
    endif()
    list(JOIN OMEGAMORPH_ACTIVE_SANITIZERS "," OMEGAMORPH_SANITIZER_FLAG)
    message(STATUS "OmegaMorph sanitizers: ${OMEGAMORPH_SANITIZER_FLAG}")
endif()

set(OMEGAMORPH_QT_COMPONENTS
    Core
    Gui
    Widgets
    Qml
    Quick
    QuickControls2
    QuickDialogs2
    QuickLayouts
    QuickShapes
    QuickTemplates2
    Multimedia
    Network
    WebSockets
    Concurrent
    Svg
)
# Qt captures deployment settings during the first find_package(Qt6) call.
# Enable native generic-Unix RPATH deployment before that capture, but defer the
# hard executable requirement until shared, supported deployment is known below.
if(UNIX AND NOT APPLE AND NOT ANDROID AND NOT CMAKE_CROSSCOMPILING)
    set(QT_DEPLOY_USE_PATCHELF ON)
    find_program(QT_DEPLOY_PATCHELF_EXECUTABLE NAMES patchelf)
endif()
find_package(Qt6 6.12 REQUIRED COMPONENTS ${OMEGAMORPH_QT_COMPONENTS})
if(BUILD_TESTING AND NOT ANDROID AND NOT IOS)
    find_package(Qt6 6.12 REQUIRED COMPONENTS Test QuickTest)
    if(NOT TARGET Qt6::qmltestrunner)
        message(FATAL_ERROR
            "The selected Qt 6.12 installation does not provide Qt6::qmltestrunner. "
            "Install the matching Qt Quick Test tools; an unrelated PATH fallback is not supported.")
    endif()
endif()
find_package(Qt6 6.12 COMPONENTS LinguistTools QUIET)
qt_standard_project_setup(REQUIRES 6.12)

option(OMEGAMORPH_ENABLE_DECART_SDK "Build the official Decart C++ LiveKit transport" ${OMEGAMORPH_ENABLE_RTC})
set(DECART_LIVEKIT_LOCAL_DIR "" CACHE PATH "Compatibility-tested LiveKit C++ SDK 1.13.1 install prefix")
if(OMEGAMORPH_ENABLE_DECART_SDK)
    if(NOT DECART_LIVEKIT_LOCAL_DIR)
        message(FATAL_ERROR
            "Realtime SDK builds require DECART_LIVEKIT_LOCAL_DIR to point to a local "
            "LiveKit C++ SDK 1.13.1 install prefix. For a non-realtime build, set "
            "OMEGAMORPH_ENABLE_RTC=0 and OMEGAMORPH_ENABLE_DECART_SDK=OFF.")
    endif()
    if(NOT IS_ABSOLUTE "${DECART_LIVEKIT_LOCAL_DIR}")
        message(FATAL_ERROR
            "DECART_LIVEKIT_LOCAL_DIR must be an absolute path; received: "
            "${DECART_LIVEKIT_LOCAL_DIR}")
    endif()
    if(NOT IS_DIRECTORY "${DECART_LIVEKIT_LOCAL_DIR}")
        message(FATAL_ERROR
            "DECART_LIVEKIT_LOCAL_DIR is not a directory: ${DECART_LIVEKIT_LOCAL_DIR}. "
            "Use the LiveKit SDK prefix containing include/, lib/, and (on Windows) bin/.")
    endif()
    file(REAL_PATH "${DECART_LIVEKIT_LOCAL_DIR}" OMEGAMORPH_LIVEKIT_PREFIX_REAL)

    # Resolve the exact local package in this directory scope as well as in Decart's
    # child scope. This validates compatibility before any dependency population.
    find_package(LiveKit 1.13.1 EXACT CONFIG QUIET
        PATHS "${DECART_LIVEKIT_LOCAL_DIR}"
        NO_DEFAULT_PATH)
    if(NOT LiveKit_FOUND)
        message(FATAL_ERROR
            "DECART_LIVEKIT_LOCAL_DIR must provide LiveKitConfig.cmake for exactly "
            "LiveKit C++ SDK 1.13.1. The package under ${DECART_LIVEKIT_LOCAL_DIR} "
            "was missing or incompatible (detected version: '${LiveKit_VERSION}'). "
            "Select a complete target-compatible SDK prefix; no SDK download is attempted.")
    endif()

    include(FetchContent)
    if(FETCHCONTENT_FULLY_DISCONNECTED AND NOT FETCHCONTENT_SOURCE_DIR_DECART
        AND NOT EXISTS "${FETCHCONTENT_BASE_DIR}/decart-src/CMakeLists.txt")
        message(FATAL_ERROR
            "FETCHCONTENT_FULLY_DISCONNECTED is ON, but Decart has not been populated in "
            "${FETCHCONTENT_BASE_DIR}/decart-src. Reuse the verified populated build tree "
            "or set FETCHCONTENT_SOURCE_DIR_DECART to a local Decart v0.3.3 source tree. "
            "Its nlohmann_json and IXWebSocket sources or installed packages must also be local.")
    endif()

    set(DECART_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
    set(DECART_BUILD_TESTS OFF CACHE BOOL "" FORCE)
    set(DECART_BUILD_REALTIME ON CACHE BOOL "" FORCE)
    # This application installs runtime binaries, not dependency SDK development trees.
    set(DECART_INSTALL OFF CACHE BOOL "" FORCE)
    set(IXWEBSOCKET_INSTALL OFF CACHE BOOL "" FORCE)
    set(JSON_Install OFF CACHE BOOL "" FORCE)
    FetchContent_Declare(decart
        GIT_REPOSITORY https://github.com/DecartAI/decart-cpp.git
        # v0.3.3, peeled to the immutable commit returned by git ls-remote.
        GIT_TAG b77b0819c071b1cc460852aabaa072e1ae1b5792
        GIT_SHALLOW FALSE)
    FetchContent_MakeAvailable(decart)

    if(NOT TARGET decart::decart)
        message(FATAL_ERROR
            "The pinned Decart source did not define decart::decart. Check "
            "FETCHCONTENT_SOURCE_DIR_DECART and restore the v0.3.3 source tree.")
    endif()
    if(NOT COMMAND decart_copy_livekit_runtime)
        message(FATAL_ERROR
            "The pinned Decart source did not provide decart_copy_livekit_runtime(). "
            "Refusing a realtime build without runtime-copy support.")
    endif()
    set(OMEGAMORPH_DECART_VERSION_HEADER
        "${decart_BINARY_DIR}/generated/decart/version.h")
    if(NOT EXISTS "${OMEGAMORPH_DECART_VERSION_HEADER}")
        message(FATAL_ERROR
            "The selected Decart source did not generate its version header. "
            "Check FETCHCONTENT_SOURCE_DIR_DECART and restore the v0.3.3 source tree.")
    endif()
    file(STRINGS "${OMEGAMORPH_DECART_VERSION_HEADER}" OMEGAMORPH_DECART_VERSION_LINE
        REGEX "^#define DECART_SDK_VERSION \"[0-9]+\\.[0-9]+\\.[0-9]+\"$")
    string(REGEX REPLACE
        "^#define DECART_SDK_VERSION \"([0-9]+\\.[0-9]+\\.[0-9]+)\"$" "\\1"
        OMEGAMORPH_DECART_VERSION "${OMEGAMORPH_DECART_VERSION_LINE}")
    if(NOT OMEGAMORPH_DECART_VERSION VERSION_EQUAL "0.3.3")
        message(FATAL_ERROR
            "OmegaMorph requires Decart SDK 0.3.3; the selected source reports "
            "'${OMEGAMORPH_DECART_VERSION}'. Check FETCHCONTENT_SOURCE_DIR_DECART.")
    endif()
    if(NOT LiveKit_VERSION)
        message(FATAL_ERROR
            "The local LiveKit package did not report a version. Use the "
            "compatibility-tested LiveKit C++ SDK 1.13.1 prefix.")
    elseif(NOT LiveKit_VERSION VERSION_EQUAL "1.13.1")
        message(FATAL_ERROR
            "OmegaMorph requires LiveKit C++ SDK 1.13.1; ${DECART_LIVEKIT_LOCAL_DIR} "
            "reports '${LiveKit_VERSION}'. Select the compatibility-tested prefix.")
    endif()

    # Decart's build-tree helper copies the FFI runtime (and both DLLs on Windows).
    # Keep that verified behavior unchanged; install rules below add both libraries
    # to desktop packages. Mobile SDK layouts are validated by their native packages.
    set(OMEGAMORPH_LIVEKIT_RUNTIME_FILES)
    if(NOT ANDROID AND NOT IOS)
        if(WIN32)
            set(OMEGAMORPH_LIVEKIT_RUNTIME_DIR "${DECART_LIVEKIT_LOCAL_DIR}/bin")
            set(OMEGAMORPH_LIVEKIT_RUNTIME_NAMES livekit.dll livekit_ffi.dll)
        elseif(APPLE OR UNIX)
            set(OMEGAMORPH_LIVEKIT_RUNTIME_DIR "${DECART_LIVEKIT_LOCAL_DIR}/lib")
            if(APPLE)
                set(OMEGAMORPH_LIVEKIT_RUNTIME_NAMES liblivekit.dylib liblivekit_ffi.dylib)
            else()
                set(OMEGAMORPH_LIVEKIT_RUNTIME_NAMES liblivekit.so liblivekit_ffi.so)
            endif()
        else()
            message(FATAL_ERROR
                "The Decart/LiveKit runtime layout is not configured for target platform "
                "'${CMAKE_SYSTEM_NAME}'. Disable the SDK or add a validated platform package.")
        endif()
        foreach(OMEGAMORPH_LIVEKIT_RUNTIME_NAME IN LISTS OMEGAMORPH_LIVEKIT_RUNTIME_NAMES)
            set(OMEGAMORPH_LIVEKIT_RUNTIME_FILE
                "${OMEGAMORPH_LIVEKIT_RUNTIME_DIR}/${OMEGAMORPH_LIVEKIT_RUNTIME_NAME}")
            if(NOT EXISTS "${OMEGAMORPH_LIVEKIT_RUNTIME_FILE}")
                message(FATAL_ERROR
                    "Missing LiveKit runtime for ${CMAKE_SYSTEM_NAME}: "
                    "${OMEGAMORPH_LIVEKIT_RUNTIME_FILE}. Use a complete SDK 1.13.1 prefix "
                    "built for this target architecture; do not copy a host SDK into a cross-build.")
            endif()
            file(REAL_PATH "${OMEGAMORPH_LIVEKIT_RUNTIME_FILE}" OMEGAMORPH_LIVEKIT_RUNTIME_REAL)
            cmake_path(IS_PREFIX OMEGAMORPH_LIVEKIT_PREFIX_REAL
                "${OMEGAMORPH_LIVEKIT_RUNTIME_REAL}" NORMALIZE OMEGAMORPH_LIVEKIT_RUNTIME_CONTAINED)
            if(NOT OMEGAMORPH_LIVEKIT_RUNTIME_CONTAINED)
                message(FATAL_ERROR
                    "LiveKit runtime resolves outside the declared SDK prefix: "
                    "${OMEGAMORPH_LIVEKIT_RUNTIME_FILE} -> ${OMEGAMORPH_LIVEKIT_RUNTIME_REAL}. "
                    "Restore a self-contained SDK under ${OMEGAMORPH_LIVEKIT_PREFIX_REAL}.")
            endif()
            list(APPEND OMEGAMORPH_LIVEKIT_RUNTIME_FILES "${OMEGAMORPH_LIVEKIT_RUNTIME_FILE}")
        endforeach()
    endif()

    set(OMEGAMORPH_DECART_LICENSE_FILE "${decart_SOURCE_DIR}/LICENSE" CACHE FILEPATH
        "Decart license notice installed with realtime packages")
    set(OMEGAMORPH_LIVEKIT_LICENSE_FILE "" CACHE FILEPATH
        "LiveKit license notice installed with realtime packages")
    if(NOT OMEGAMORPH_LIVEKIT_LICENSE_FILE)
        foreach(OMEGAMORPH_LIVEKIT_LICENSE_CANDIDATE IN ITEMS
            "${DECART_LIVEKIT_LOCAL_DIR}/share/livekit/LICENSE"
            "${DECART_LIVEKIT_LOCAL_DIR}/LICENSE"
            "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/LiveKit.txt")
            if(EXISTS "${OMEGAMORPH_LIVEKIT_LICENSE_CANDIDATE}")
                set(OMEGAMORPH_LIVEKIT_LICENSE_FILE "${OMEGAMORPH_LIVEKIT_LICENSE_CANDIDATE}")
                break()
            endif()
        endforeach()
    endif()

    message(STATUS "OmegaMorph Decart SDK: ${OMEGAMORPH_DECART_VERSION}")
    message(STATUS "OmegaMorph LiveKit SDK: ${LiveKit_VERSION} (${DECART_LIVEKIT_LOCAL_DIR})")
    if(FETCHCONTENT_SOURCE_DIR_DECART)
        message(STATUS "OmegaMorph Decart local source: ${FETCHCONTENT_SOURCE_DIR_DECART}")
    endif()
endif()

add_subdirectory(../common/streamserver "${CMAKE_BINARY_DIR}/_streamserver")
add_subdirectory(../common/i18n "${CMAKE_BINARY_DIR}/_i18n")

set(OMEGAMORPH_CORE_SOURCES
    src/core/AppController.cpp
    src/core/Settings.cpp
    src/core/SecureStore.cpp
    src/core/DeviceIdentity.cpp
    src/core/FontRegistry.cpp
    src/core/LocaleController.cpp
    src/core/MediaController.cpp
    src/core/PlatformServices.cpp
    src/core/SessionController.cpp
    src/services/ApiClient.cpp
    src/services/CardFieldValidation.cpp
    src/services/BalanceWebSocketClient.cpp
    src/core/AuthSession.cpp
    src/services/DecartLiveKitSession.cpp
    src/services/DecartCppDriver.cpp
    src/services/RealtimeSignaling.cpp
    src/models/ModelRegistry.cpp
    src/models/BuiltinPresets.cpp
    src/models/PresetModel.cpp
    src/models/UsageModel.cpp
    src/models/BillingModel.cpp
    src/models/BillingAutoTopUp.cpp
    src/models/BillingLedger.cpp
    src/models/BillingOrders.cpp
    src/models/BillingPolling.cpp
)

set(OMEGAMORPH_CORE_HEADERS
    src/core/AppController.h
    src/core/Settings.h
    src/core/SecureStore.h
    src/core/DeviceIdentity.h
    src/core/FontRegistry.h
    src/core/LocaleController.h
    src/core/MediaController.h
    src/core/PlatformServices.h
    src/core/SessionController.h
    src/services/ApiClient.h
    src/services/CardFieldValidation.h
    src/services/BalanceWebSocketClient.h
    src/core/AuthSession.h
    src/services/DecartLiveKitSession.h
    src/services/DecartCppDriver.h
    src/services/RealtimeSignaling.h
    src/models/ModelRegistry.h
    src/models/BuiltinPresets.h
    src/models/PresetModel.h
    src/models/UsageModel.h
    src/models/BillingModel.h
)

# Stage 4 services are integrated only after both halves of their implementation
# are present. This keeps partial parallel-lane checkouts buildable while retaining
# explicit source/header lists (no source globbing).
if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/core/LicenseController.cpp"
    AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/core/LicenseController.h")
    list(APPEND OMEGAMORPH_CORE_SOURCES src/core/LicenseController.cpp)
    list(APPEND OMEGAMORPH_CORE_HEADERS src/core/LicenseController.h)
    set(OMEGAMORPH_HAVE_LICENSE_CONTROLLER ON)
else()
    set(OMEGAMORPH_HAVE_LICENSE_CONTROLLER OFF)
endif()

if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/core/PresetSyncController.cpp"
    AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/core/PresetSyncController.h")
    list(APPEND OMEGAMORPH_CORE_SOURCES src/core/PresetSyncController.cpp)
    list(APPEND OMEGAMORPH_CORE_HEADERS src/core/PresetSyncController.h)
    set(OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER ON)
else()
    set(OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER OFF)
endif()

if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/core/AccountServices.cpp"
    AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/core/AccountServices.h")
    list(APPEND OMEGAMORPH_CORE_SOURCES src/core/AccountServices.cpp)
    list(APPEND OMEGAMORPH_CORE_HEADERS src/core/AccountServices.h)
    set(OMEGAMORPH_HAVE_ACCOUNT_SERVICES ON)
else()
    set(OMEGAMORPH_HAVE_ACCOUNT_SERVICES OFF)
endif()

function(omegamorph_enable_strict_warnings target)
    if(MSVC)
        target_compile_options(${target} PRIVATE /W4 /permissive- /EHsc /Zc:__cplusplus)
        if(OMEGAMORPH_WARNINGS_AS_ERRORS)
            target_compile_options(${target} PRIVATE /WX)
        endif()
    else()
        target_compile_options(${target} PRIVATE
            -Wall
            -Wextra
            -Wpedantic
            -Wshadow
            -Wformat=2
            -Wundef
            -Wcast-align
            -Wnon-virtual-dtor
            -Woverloaded-virtual
        )
        if(OMEGAMORPH_WARNINGS_AS_ERRORS)
            target_compile_options(${target} PRIVATE -Werror)
        endif()
    endif()
endfunction()

if(OMEGAMORPH_ACTIVE_SANITIZERS)
    add_library(OmegaMorphSanitizers INTERFACE)
    target_compile_options(OmegaMorphSanitizers INTERFACE
        "-fsanitize=${OMEGAMORPH_SANITIZER_FLAG}"
        -fno-omit-frame-pointer
    )
    target_link_options(OmegaMorphSanitizers INTERFACE
        "-fsanitize=${OMEGAMORPH_SANITIZER_FLAG}"
    )
endif()

add_library(OmegaMorphCore STATIC
    ${OMEGAMORPH_CORE_SOURCES}
    ${OMEGAMORPH_CORE_HEADERS}
)
add_library(OmegaMorph::Core ALIAS OmegaMorphCore)
target_include_directories(OmegaMorphCore PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
    "${CMAKE_CURRENT_SOURCE_DIR}/../common"
)
target_compile_definitions(OmegaMorphCore PUBLIC
    OMEGAMORPH_API_BASE_URL="${OMEGAMORPH_API_BASE_URL}"
    OMEGAMORPH_API_URL="${OMEGAMORPH_API_BASE_URL}"
    OMEGAMORPH_PRODUCT_ID="${OMEGAMORPH_PRODUCT_ID}"
    OMEGAMORPH_UPDATE_HOSTS="${OMEGAMORPH_UPDATE_HOSTS}"
    OMEGAMORPH_APP_VERSION="${PROJECT_VERSION}"
    OMEGAMORPH_VERSION="${PROJECT_VERSION}"
    OMEGAMORPH_ENABLE_RTC=$<BOOL:${OMEGAMORPH_ENABLE_RTC}>
    OMEGAMORPH_ENABLE_STREAM_SERVER=$<BOOL:${OMEGAMORPH_ENABLE_STREAM_SERVER}>
    OMEGAMORPH_ENABLE_RECORDING=$<BOOL:${OMEGAMORPH_ENABLE_RECORDING}>
    OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS=$<BOOL:${OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS}>
    OMEGAMORPH_HAVE_LICENSE_CONTROLLER=$<BOOL:${OMEGAMORPH_HAVE_LICENSE_CONTROLLER}>
    OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER=$<BOOL:${OMEGAMORPH_HAVE_PRESET_SYNC_CONTROLLER}>
    OMEGAMORPH_HAVE_ACCOUNT_SERVICES=$<BOOL:${OMEGAMORPH_HAVE_ACCOUNT_SERVICES}>
)
target_link_libraries(OmegaMorphCore PUBLIC
    Qt6::Core
    Qt6::Gui
    Qt6::Qml
    Qt6::Quick
    Qt6::Multimedia
    Qt6::Network
    Qt6::WebSockets
    Qt6::Concurrent
    StreamServer
    CommonI18n
)
if(OMEGAMORPH_ACTIVE_SANITIZERS)
    # PUBLIC usage requirements instrument the application and every Qt Test
    # executable as well as the static core, and add the matching link runtimes.
    target_link_libraries(OmegaMorphCore PUBLIC OmegaMorphSanitizers)
endif()
if(OMEGAMORPH_ENABLE_DECART_SDK)
    target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_WITH_DECART=1)
    target_link_libraries(OmegaMorphCore PUBLIC decart::decart)
endif()
omegamorph_enable_strict_warnings(OmegaMorphCore)

if(UNIX AND NOT APPLE)
    # The prebuilt LiveKit SDK is linked against the OpenSSL 3 SONAME set.
    # Resolving our own crypto to the same generation keeps one OpenSSL in the
    # process instead of mixing libssl.so.3 and libssl.so.4.
    find_package(OpenSSL 3...<4 QUIET CONFIG COMPONENTS Crypto
                 PATHS "/usr/lib/openssl-3/cmake")
    if(NOT OpenSSL_FOUND)
        find_package(OpenSSL QUIET)
    endif()
    if(OpenSSL_FOUND)
        target_compile_definitions(OmegaMorphCore PRIVATE OMEGAMORPH_HAVE_OPENSSL=1)
        target_link_libraries(OmegaMorphCore PRIVATE OpenSSL::Crypto)
    elseif(ANDROID)
        message(WARNING
            "Android secure storage is unavailable without native OpenSSL. "
            "Provide OpenSSL for the authenticated file vault or add a Keystore backend before shipping credentials.")
    else()
        message(WARNING
            "Native OS-backed secure storage is unavailable without OpenSSL on this Unix target. "
            "Provide OpenSSL or add a native secret-service backend before shipping credentials.")
    endif()
endif()

# Native Secret Service forwarding is strictly a desktop-Unix capability.
# Discovery remains optional: the existing authenticated file vault (or the
# honest unavailable result without OpenSSL) is preserved when it is absent.
option(OMEGAMORPH_ENABLE_LIBSECRET "Enable desktop-Unix Secret Service forwarding" ON)
set(OMEGAMORPH_HAVE_LIBSECRET OFF)
if(UNIX AND NOT APPLE AND NOT ANDROID AND OMEGAMORPH_ENABLE_LIBSECRET)
    find_package(PkgConfig QUIET)
    if(PkgConfig_FOUND)
        pkg_check_modules(OMEGAMORPH_LIBSECRET QUIET IMPORTED_TARGET libsecret-1)
    endif()
    if(TARGET PkgConfig::OMEGAMORPH_LIBSECRET)
        set(OMEGAMORPH_HAVE_LIBSECRET ON)
        target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_HAVE_LIBSECRET=1)
        target_link_libraries(OmegaMorphCore PUBLIC PkgConfig::OMEGAMORPH_LIBSECRET)
        message(STATUS
            "OmegaMorph libsecret: ${OMEGAMORPH_LIBSECRET_VERSION}; native forwarding compiled, no service probe performed")
    else()
        message(STATUS
            "OmegaMorph libsecret: not found; native Secret Service forwarding is disabled")
    endif()
endif()
# Persist only feature provenance for package inspection; this is not a service
# availability claim and is never enabled for Android or Apple targets.
set(OMEGAMORPH_HAVE_LIBSECRET "${OMEGAMORPH_HAVE_LIBSECRET}" CACHE INTERNAL
    "Whether desktop-Unix libsecret forwarding was compiled")

qt_add_executable(OmegaMorph
    WIN32 MACOSX_BUNDLE
    "${CMAKE_CURRENT_SOURCE_DIR}/src/main.cpp"
)
target_link_libraries(OmegaMorph PRIVATE
    OmegaMorph::Core
    Qt6::QuickControls2
    Qt6::QuickDialogs2
    Qt6::QuickLayouts
    Qt6::QuickShapes
    Qt6::QuickTemplates2
    Qt6::Svg
)
# main.cpp uses QApplication and QPalette without mobile guards. Keep the
# application contract identical on desktop and mobile instead of compiling a
# mobile target without the QApplication implementation and include paths.
if(NOT TARGET Qt6::Widgets)
    message(FATAL_ERROR "OmegaMorph requires Qt6::Widgets for its unguarded QApplication entry point")
endif()
target_link_libraries(OmegaMorph PRIVATE Qt6::Widgets)
get_target_property(OMEGAMORPH_APPLICATION_LINK_LIBRARIES OmegaMorph LINK_LIBRARIES)
list(FIND OMEGAMORPH_APPLICATION_LINK_LIBRARIES Qt6::Widgets OMEGAMORPH_WIDGETS_LINK_INDEX)
if(OMEGAMORPH_WIDGETS_LINK_INDEX EQUAL -1)
    message(FATAL_ERROR "OmegaMorph must link Qt6::Widgets on every target platform")
endif()
target_compile_definitions(OmegaMorph PRIVATE
    OMEGAMORPH_QML_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/qml"
)
omegamorph_enable_strict_warnings(OmegaMorph)
if(OMEGAMORPH_ENABLE_DECART_SDK)
    decart_copy_livekit_runtime(OmegaMorph)
endif()

file(GLOB_RECURSE OMEGAMORPH_QML_FILES
    RELATIVE "${CMAKE_CURRENT_SOURCE_DIR}"
    CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/qml/*.qml"
)
list(SORT OMEGAMORPH_QML_FILES)
foreach(OMEGAMORPH_QML_FILE IN LISTS OMEGAMORPH_QML_FILES)
    string(REGEX REPLACE "^qml/" "" OMEGAMORPH_QML_ALIAS "${OMEGAMORPH_QML_FILE}")
    set_source_files_properties("${OMEGAMORPH_QML_FILE}" PROPERTIES QT_RESOURCE_ALIAS "${OMEGAMORPH_QML_ALIAS}")
    if(OMEGAMORPH_QML_FILE MATCHES "^qml/theme/(Colors|Theme|Metrics)\\.qml$")
        set_source_files_properties("${OMEGAMORPH_QML_FILE}" PROPERTIES QT_QML_SINGLETON_TYPE TRUE)
    endif()
endforeach()

qt_add_qml_module(OmegaMorph
    URI OmegaMorph
    VERSION 1.0
    QML_FILES ${OMEGAMORPH_QML_FILES}
)

if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/resources/resources.qrc")
    target_sources(OmegaMorph PRIVATE resources/resources.qrc)
endif()

if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/i18n/omegamorph_en.ts")
    set(OMEGAMORPH_TS_FILE "${CMAKE_CURRENT_SOURCE_DIR}/i18n/omegamorph_en.ts")
    if(Qt6LinguistTools_FOUND)
        qt_add_translations(OmegaMorph
            TS_FILES "${OMEGAMORPH_TS_FILE}"
            RESOURCE_PREFIX "/i18n"
            LUPDATE_OPTIONS
        )
    else()
        message(WARNING "Qt LinguistTools was not found; translation catalog update targets are unavailable")
    endif()
    qt_add_resources(OmegaMorph "omegamorph_i18n_catalog"
        PREFIX "/i18n"
        BASE "i18n"
        FILES i18n/omegamorph_en.ts
    )
endif()

if(ANDROID)
    target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_PLATFORM_ANDROID=1)
    set(OMEGAMORPH_ANDROID_TEMPLATE
        "${CMAKE_CURRENT_SOURCE_DIR}/packaging/android/AndroidManifest.xml.in")
    if(NOT EXISTS "${OMEGAMORPH_ANDROID_TEMPLATE}")
        message(FATAL_ERROR
            "Android package metadata template is missing at "
            "packaging/android/AndroidManifest.xml.in; cannot produce a configured APK/AAB manifest.")
    endif()
    set(OMEGAMORPH_ANDROID_PACKAGE_SOURCE_DIR
        "${CMAKE_CURRENT_BINARY_DIR}/android-package")
    file(MAKE_DIRECTORY "${OMEGAMORPH_ANDROID_PACKAGE_SOURCE_DIR}")
    file(COPY "${CMAKE_CURRENT_SOURCE_DIR}/packaging/android/src"
         DESTINATION "${OMEGAMORPH_ANDROID_PACKAGE_SOURCE_DIR}")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/packaging/android/src"
        "${CMAKE_CURRENT_SOURCE_DIR}/packaging/android/res")
    set(OMEGAMORPH_ANDROID_MANIFEST
        "${OMEGAMORPH_ANDROID_PACKAGE_SOURCE_DIR}/AndroidManifest.xml")
    include("${CMAKE_CURRENT_SOURCE_DIR}/packaging/android/ConfigureManifest.cmake")
    set_target_properties(OmegaMorph PROPERTIES
        QT_ANDROID_PACKAGE_SOURCE_DIR "${OMEGAMORPH_ANDROID_PACKAGE_SOURCE_DIR}"
    )
elseif(IOS)
    target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_PLATFORM_IOS=1)
    if(NOT CMAKE_GENERATOR STREQUAL "Xcode")
        message(FATAL_ERROR
            "iOS asset-catalog compilation requires the Xcode generator; "
            "no host-side actool fallback is used")
    endif()
    include("${CMAKE_CURRENT_SOURCE_DIR}/cmake/ConfigureIOSAssets.cmake")
    omegamorph_target_ios_assets(OmegaMorph "${CMAKE_CURRENT_SOURCE_DIR}")
    set_target_properties(OmegaMorph PROPERTIES
        MACOSX_BUNDLE_BUNDLE_NAME "OmegaMorph"
        MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
    )
elseif(WIN32)
    target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_PLATFORM_WINDOWS=1 OMEGAMORPH_PLATFORM_DESKTOP=1)
elseif(APPLE)
    target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_PLATFORM_MACOS=1 OMEGAMORPH_PLATFORM_DESKTOP=1)
    include("${CMAKE_CURRENT_SOURCE_DIR}/cmake/ConfigureMacOSInfoPlist.cmake")
    omegamorph_configure_macos_info_plist(
        "${CMAKE_CURRENT_SOURCE_DIR}"
        "${CMAKE_CURRENT_BINARY_DIR}"
        OMEGAMORPH_MACOS_INFO_PLIST)
    set_target_properties(OmegaMorph PROPERTIES
        MACOSX_BUNDLE_BUNDLE_NAME "OmegaMorph"
        MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        MACOSX_BUNDLE_GUI_IDENTIFIER "com.omegarevelation.omegamorph"
        MACOSX_BUNDLE_INFO_PLIST "${OMEGAMORPH_MACOS_INFO_PLIST}"
    )
elseif(CMAKE_SYSTEM_NAME STREQUAL "OpenBSD")
    target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_PLATFORM_OPENBSD=1 OMEGAMORPH_PLATFORM_DESKTOP=1)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_PLATFORM_LINUX=1 OMEGAMORPH_PLATFORM_DESKTOP=1)
elseif(UNIX)
    target_compile_definitions(OmegaMorphCore PUBLIC OMEGAMORPH_PLATFORM_UNIX=1 OMEGAMORPH_PLATFORM_DESKTOP=1)
else()
    message(FATAL_ERROR "OmegaMorph has no platform adapter for target system '${CMAKE_SYSTEM_NAME}'")
endif()

if(WIN32)
    target_link_libraries(OmegaMorphCore PRIVATE Crypt32)
endif()
if(APPLE)
    find_library(OMEGAMORPH_SECURITY_FRAMEWORK Security REQUIRED)
    target_link_libraries(OmegaMorphCore PRIVATE "${OMEGAMORPH_SECURITY_FRAMEWORK}")
endif()

# The generic property list is iOS-only. macOS selects packaging/macos/Info.plist
# above so this block cannot overwrite the desktop metadata or bundle identifier.
if(IOS)
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/packaging/Info.plist")
        set_target_properties(OmegaMorph PROPERTIES
            MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/packaging/Info.plist"
        )
    else()
        message(WARNING
            "iOS bundle metadata is missing at packaging/Info.plist; CMake/Qt defaults "
            "will be used. Supply the application property list before signing or distribution.")
    endif()
endif()

if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_CXX_COMPILER_ID MATCHES "^(GNU|Clang)$")
    target_compile_options(OmegaMorphCore PRIVATE
        $<$<CONFIG:Release,RelWithDebInfo>:-fstack-protector-strong;-D_FORTIFY_SOURCE=3;-fPIE>
    )
    target_compile_options(OmegaMorph PRIVATE
        $<$<CONFIG:Release,RelWithDebInfo>:-fstack-protector-strong;-D_FORTIFY_SOURCE=3;-fPIE>
    )
    target_link_options(OmegaMorph PRIVATE
        $<$<CONFIG:Release,RelWithDebInfo>:-pie;-Wl,-z,relro,-z,now>
    )
elseif(MSVC)
    target_link_options(OmegaMorph PRIVATE
        $<$<CONFIG:Release,RelWithDebInfo>:/DYNAMICBASE;/NXCOMPAT>
    )
    if(CMAKE_SIZEOF_VOID_P EQUAL 8)
        target_link_options(OmegaMorph PRIVATE
            $<$<CONFIG:Release,RelWithDebInfo>:/HIGHENTROPYVA>
        )
    endif()
endif()

if(BUILD_TESTING AND NOT ANDROID AND NOT IOS)
    add_executable(OmegaMorph_smoke_test tests/smoke.cpp)
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/loopback_api.h")
        target_sources(OmegaMorph_smoke_test PRIVATE tests/loopback_api.h)
    endif()
    target_link_libraries(OmegaMorph_smoke_test PRIVATE OmegaMorph::Core Qt6::Test)
    omegamorph_enable_strict_warnings(OmegaMorph_smoke_test)
    add_test(NAME omegamorph_smoke COMMAND OmegaMorph_smoke_test)
    set_tests_properties(omegamorph_smoke PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
        TIMEOUT 120
    )

    add_executable(OmegaMorph_decart_capture_remediation_test
        tests/decart_livekit_session_remediation.cpp
    )
    target_link_libraries(OmegaMorph_decart_capture_remediation_test PRIVATE OmegaMorph::Core Qt6::Test)
    omegamorph_enable_strict_warnings(OmegaMorph_decart_capture_remediation_test)
    add_test(NAME omegamorph_decart_capture_remediation COMMAND OmegaMorph_decart_capture_remediation_test)
    set_tests_properties(omegamorph_decart_capture_remediation PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
        TIMEOUT 90
    )

    add_executable(OmegaMorph_preset_filter_remediation_test tests/preset_filter_remediation.cpp)
    target_link_libraries(OmegaMorph_preset_filter_remediation_test PRIVATE OmegaMorph::Core Qt6::Test)
    omegamorph_enable_strict_warnings(OmegaMorph_preset_filter_remediation_test)
    add_test(NAME omegamorph_preset_filter_remediation COMMAND OmegaMorph_preset_filter_remediation_test)
    set_tests_properties(omegamorph_preset_filter_remediation PROPERTIES TIMEOUT 30)

    add_executable(OmegaMorph_license_secret_remediation_test tests/license_secret_remediation.cpp)
    target_link_libraries(OmegaMorph_license_secret_remediation_test PRIVATE OmegaMorph::Core Qt6::Test)
    omegamorph_enable_strict_warnings(OmegaMorph_license_secret_remediation_test)
    add_test(NAME omegamorph_license_secret_remediation COMMAND OmegaMorph_license_secret_remediation_test)
    set_tests_properties(omegamorph_license_secret_remediation PROPERTIES TIMEOUT 30)

    add_executable(OmegaMorph_update_url_remediation_test tests/update_url_remediation.cpp)
    target_link_libraries(OmegaMorph_update_url_remediation_test PRIVATE OmegaMorph::Core Qt6::Test)
    omegamorph_enable_strict_warnings(OmegaMorph_update_url_remediation_test)
    add_test(NAME omegamorph_update_url_remediation COMMAND OmegaMorph_update_url_remediation_test)
    set_tests_properties(omegamorph_update_url_remediation PROPERTIES TIMEOUT 30)

    add_executable(OmegaMorph_recovery_remediation_test
        tests/recovery_remediation.cpp
        tests/loopback_api.h
    )
    target_link_libraries(OmegaMorph_recovery_remediation_test PRIVATE OmegaMorph::Core Qt6::Test)
    omegamorph_enable_strict_warnings(OmegaMorph_recovery_remediation_test)
    add_test(NAME omegamorph_recovery_remediation COMMAND OmegaMorph_recovery_remediation_test)
    set_tests_properties(omegamorph_recovery_remediation PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
        TIMEOUT 60
    )

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/frontend_integration.cpp")
        add_executable(OmegaMorph_frontend_integration_test tests/frontend_integration.cpp)
        if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/settings_securestore_integration.cpp"
            AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/settings_securestore_integration.h")
            target_sources(OmegaMorph_frontend_integration_test PRIVATE
                tests/settings_securestore_integration.cpp
                tests/settings_securestore_integration.h
            )
        endif()
        if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/loopback_api.h")
            target_sources(OmegaMorph_frontend_integration_test PRIVATE tests/loopback_api.h)
        endif()
        target_link_libraries(OmegaMorph_frontend_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_frontend_integration_test)
        add_test(NAME omegamorph_frontend_integration COMMAND OmegaMorph_frontend_integration_test)
        set_tests_properties(omegamorph_frontend_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 180
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/stage5_platform_integration.cpp")
        add_executable(OmegaMorph_stage5_platform_integration_test tests/stage5_platform_integration.cpp)
        target_link_libraries(OmegaMorph_stage5_platform_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_stage5_platform_integration_test)
        add_test(NAME omegamorph_stage5_platform_integration COMMAND OmegaMorph_stage5_platform_integration_test)
        set_tests_properties(omegamorph_stage5_platform_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 120
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/settings_securestore_main.cpp")
        add_executable(OmegaMorph_settings_securestore_integration_test
            tests/settings_securestore_main.cpp
            tests/settings_securestore_integration.cpp
            tests/settings_securestore_integration.h
        )
        target_link_libraries(OmegaMorph_settings_securestore_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        if(OMEGAMORPH_HAVE_LIBSECRET)
            # Only this dedicated executable supplies link-time libsecret API
            # doubles. Other tests and production continue to use the real backend.
            target_compile_definitions(OmegaMorph_settings_securestore_integration_test PRIVATE
                OMEGAMORPH_SECURESTORE_NATIVE_TEST_DOUBLE=1)
            if(OpenSSL_FOUND)
                # Match OmegaMorphCore's compiled-in vault state; the test source
                # otherwise expects the native-only contract by mistake.
                target_compile_definitions(OmegaMorph_settings_securestore_integration_test PRIVATE
                    OMEGAMORPH_HAVE_OPENSSL=1)
            endif()
            if(CMAKE_CXX_COMPILER_ID MATCHES "^(GNU|Clang)$")
                # The executable defines every libsecret symbol it needs. Drop the
                # real dependency from this double-only test binary.
                target_link_options(OmegaMorph_settings_securestore_integration_test PRIVATE
                    "-Wl,--as-needed")
            endif()
        endif()
        omegamorph_enable_strict_warnings(OmegaMorph_settings_securestore_integration_test)
        add_test(NAME omegamorph_settings_securestore_integration COMMAND OmegaMorph_settings_securestore_integration_test)
        set_tests_properties(omegamorph_settings_securestore_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 180
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/account_services_integration.cpp")
        add_executable(OmegaMorph_account_services_integration_test
            tests/account_services_integration.cpp
            tests/account_services_integration.h
        )
        target_link_libraries(OmegaMorph_account_services_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_account_services_integration_test)
        add_test(NAME omegamorph_account_services_integration COMMAND OmegaMorph_account_services_integration_test)
        set_tests_properties(omegamorph_account_services_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 120
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/auth_session_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/auth_session_integration.h")
        add_executable(OmegaMorph_auth_session_integration_test
            tests/auth_session_integration.cpp
            tests/auth_session_integration.h
        )
        target_link_libraries(OmegaMorph_auth_session_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_auth_session_integration_test)
        add_test(NAME omegamorph_auth_session_integration COMMAND OmegaMorph_auth_session_integration_test)
        set_tests_properties(omegamorph_auth_session_integration PROPERTIES TIMEOUT 180)
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/model_registry_integration.cpp")
        add_executable(OmegaMorph_model_registry_integration_test
            tests/model_registry_integration.cpp
            tests/model_registry_integration.h
        )
        target_link_libraries(OmegaMorph_model_registry_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_model_registry_integration_test)
        add_test(NAME omegamorph_model_registry_integration COMMAND OmegaMorph_model_registry_integration_test)
        set_tests_properties(omegamorph_model_registry_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 120
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/realtime_signaling_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/realtime_signaling_integration.h")
        add_executable(OmegaMorph_realtime_signaling_integration_test
            tests/realtime_signaling_integration.cpp
            tests/realtime_signaling_integration.h
        )
        target_link_libraries(OmegaMorph_realtime_signaling_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_realtime_signaling_integration_test)
        add_test(NAME omegamorph_realtime_signaling_integration COMMAND OmegaMorph_realtime_signaling_integration_test)
        set_tests_properties(omegamorph_realtime_signaling_integration PROPERTIES TIMEOUT 180)
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/balance_websocket_integration.cpp")
        add_executable(OmegaMorph_balance_websocket_integration_test
            tests/balance_websocket_integration.cpp
        )
        target_link_libraries(OmegaMorph_balance_websocket_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_balance_websocket_integration_test)
        add_test(NAME omegamorph_balance_websocket_integration COMMAND OmegaMorph_balance_websocket_integration_test)
        set_tests_properties(omegamorph_balance_websocket_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 120
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/preset_sync_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/preset_sync_integration.h")
        add_executable(OmegaMorph_preset_sync_integration_test
            tests/preset_sync_integration.cpp
            tests/preset_sync_integration.h
        )
        target_link_libraries(OmegaMorph_preset_sync_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_preset_sync_integration_test)
        add_test(NAME omegamorph_preset_sync_integration COMMAND OmegaMorph_preset_sync_integration_test)
        set_tests_properties(omegamorph_preset_sync_integration PROPERTIES TIMEOUT 120)
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/usage_model_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/usage_model_integration.h")
        add_executable(OmegaMorph_usage_model_integration_test
            tests/usage_model_integration.cpp
            tests/usage_model_integration.h
        )
        target_link_libraries(OmegaMorph_usage_model_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_usage_model_integration_test)
        add_test(NAME omegamorph_usage_model_integration COMMAND OmegaMorph_usage_model_integration_test)
        set_tests_properties(omegamorph_usage_model_integration PROPERTIES TIMEOUT 120)
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/media_controller_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/media_controller_integration.h")
        add_executable(OmegaMorph_media_controller_integration_test
            tests/media_controller_integration.cpp
            tests/media_controller_integration.h
        )
        target_link_libraries(OmegaMorph_media_controller_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_media_controller_integration_test)
        add_test(NAME omegamorph_media_controller_integration COMMAND OmegaMorph_media_controller_integration_test)
        set_tests_properties(omegamorph_media_controller_integration PROPERTIES TIMEOUT 120)
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/session_controller_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/session_controller_integration.h")
        add_executable(OmegaMorph_session_controller_integration_test
            tests/session_controller_integration.cpp
            tests/session_controller_integration.h
        )
        target_link_libraries(OmegaMorph_session_controller_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_session_controller_integration_test)
        add_test(NAME omegamorph_session_controller_integration COMMAND OmegaMorph_session_controller_integration_test)
        set_tests_properties(omegamorph_session_controller_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 120
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/preset_model_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/preset_model_integration.h")
        add_executable(OmegaMorph_preset_model_integration_test
            tests/preset_model_integration.cpp
            tests/preset_model_integration.h
        )
        target_link_libraries(OmegaMorph_preset_model_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_preset_model_integration_test)
        add_test(NAME omegamorph_preset_model_integration COMMAND OmegaMorph_preset_model_integration_test)
        set_tests_properties(omegamorph_preset_model_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 180
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/api_client_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/api_client_integration.h")
        add_executable(OmegaMorph_api_client_integration_test
            tests/api_client_integration.cpp
            tests/api_client_integration.h
        )
        target_link_libraries(OmegaMorph_api_client_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_api_client_integration_test)
        add_test(NAME omegamorph_api_client_integration COMMAND OmegaMorph_api_client_integration_test)
        set_tests_properties(omegamorph_api_client_integration PROPERTIES TIMEOUT 180)
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/billing_model_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/billing_model_integration.h")
        add_executable(OmegaMorph_billing_model_integration_test
            tests/billing_model_integration.cpp
            tests/billing_model_integration.h
        )
        target_link_libraries(OmegaMorph_billing_model_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_billing_model_integration_test)
        add_test(NAME omegamorph_billing_model_integration COMMAND OmegaMorph_billing_model_integration_test)
        set_tests_properties(omegamorph_billing_model_integration PROPERTIES TIMEOUT 180)
    endif()

    # Flutterwave v4 card-field validation (NO crypto, NO key material — the
    # merchant key lives only on the backend): Luhn/expiry/CVV codes and the
    # plaintext wire-shape normalization the order call posts.
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/flutterwave_card.cpp")
        add_executable(OmegaMorph_flutterwave_card_test
            tests/flutterwave_card.cpp
            src/services/CardFieldValidation.cpp
        )
        target_include_directories(OmegaMorph_flutterwave_card_test PRIVATE src ../common)
        target_compile_definitions(OmegaMorph_flutterwave_card_test PRIVATE
            OMEGAMORPH_API_BASE_URL="${OMEGAMORPH_API_BASE_URL}"
            OMEGAMORPH_PRODUCT_ID="${OMEGAMORPH_PRODUCT_ID}")
        target_link_libraries(OmegaMorph_flutterwave_card_test PRIVATE Qt6::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_flutterwave_card_test)
        add_test(NAME omegamorph_flutterwave_card COMMAND OmegaMorph_flutterwave_card_test)
        set_tests_properties(omegamorph_flutterwave_card PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen;NO_AT_BRIDGE=1"
            TIMEOUT 60
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/license_controller_integration.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/license_controller_integration.h")
        add_executable(OmegaMorph_license_controller_integration_test
            tests/license_controller_integration.cpp
            tests/license_controller_integration.h
        )
        target_link_libraries(OmegaMorph_license_controller_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_license_controller_integration_test)
        add_test(NAME omegamorph_license_controller_integration COMMAND OmegaMorph_license_controller_integration_test)
        set_tests_properties(omegamorph_license_controller_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 120
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/memory_stress_integration.cpp")
        add_executable(OmegaMorph_memory_stress_integration_test tests/memory_stress_integration.cpp)
        target_link_libraries(OmegaMorph_memory_stress_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_memory_stress_integration_test)
        add_test(NAME omegamorph_memory_stress_integration COMMAND OmegaMorph_memory_stress_integration_test)
        set_tests_properties(omegamorph_memory_stress_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 300
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/api_failure_integration.cpp")
        add_executable(OmegaMorph_api_failure_integration_test tests/api_failure_integration.cpp)
        target_link_libraries(OmegaMorph_api_failure_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_api_failure_integration_test)
        add_test(NAME omegamorph_api_failure_integration COMMAND OmegaMorph_api_failure_integration_test)
        set_tests_properties(omegamorph_api_failure_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 180
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/persistence_stress_integration.cpp")
        add_executable(OmegaMorph_persistence_stress_integration_test tests/persistence_stress_integration.cpp)
        target_link_libraries(OmegaMorph_persistence_stress_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_persistence_stress_integration_test)
        add_test(NAME omegamorph_persistence_stress_integration COMMAND OmegaMorph_persistence_stress_integration_test)
        set_tests_properties(omegamorph_persistence_stress_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 300
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/performance_regression.cpp")
        add_executable(OmegaMorph_performance_regression_test tests/performance_regression.cpp)
        target_link_libraries(OmegaMorph_performance_regression_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_performance_regression_test)
        add_test(NAME omegamorph_performance_regression COMMAND OmegaMorph_performance_regression_test)
        set_tests_properties(omegamorph_performance_regression PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 120
        )
    endif()

    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/backend_e2e_harness.cpp"
        AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/backend_e2e_harness.h")
        add_executable(OmegaMorph_backend_e2e_integration_test
            tests/backend_e2e_harness.cpp
            tests/backend_e2e_harness.h
        )
        target_link_libraries(OmegaMorph_backend_e2e_integration_test PRIVATE OmegaMorph::Core Qt6::Test)
        omegamorph_enable_strict_warnings(OmegaMorph_backend_e2e_integration_test)
        add_test(NAME omegamorph_backend_e2e_integration COMMAND OmegaMorph_backend_e2e_integration_test)
        set_tests_properties(omegamorph_backend_e2e_integration PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
            TIMEOUT 240
        )
    endif()

    # Do not depend on a CTest preset or build.sh to make GUI-linked tests
    # headless. This also covers custom QGuiApplication entry points that had
    # no per-test environment when ctest was invoked directly.
    set(OMEGAMORPH_NATIVE_TESTS
        omegamorph_smoke
        omegamorph_decart_capture_remediation
        omegamorph_preset_filter_remediation
        omegamorph_license_secret_remediation
        omegamorph_update_url_remediation
        omegamorph_recovery_remediation
        omegamorph_frontend_integration
        omegamorph_stage5_platform_integration
        omegamorph_settings_securestore_integration
        omegamorph_account_services_integration
        omegamorph_auth_session_integration
        omegamorph_model_registry_integration
        omegamorph_realtime_signaling_integration
        omegamorph_balance_websocket_integration
        omegamorph_preset_sync_integration
        omegamorph_usage_model_integration
        omegamorph_media_controller_integration
        omegamorph_session_controller_integration
        omegamorph_preset_model_integration
        omegamorph_api_client_integration
        omegamorph_billing_model_integration
        omegamorph_license_controller_integration
        omegamorph_memory_stress_integration
        omegamorph_api_failure_integration
        omegamorph_persistence_stress_integration
        omegamorph_performance_regression
    )
    foreach(OMEGAMORPH_NATIVE_TEST IN LISTS OMEGAMORPH_NATIVE_TESTS)
        if(TEST "${OMEGAMORPH_NATIVE_TEST}")
            set_tests_properties("${OMEGAMORPH_NATIVE_TEST}" PROPERTIES
                ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
        endif()
    endforeach()

    add_test(NAME omegamorph_qml_runtime COMMAND OmegaMorph --verify-qml)
    set_tests_properties(omegamorph_qml_runtime PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen"
        TIMEOUT 120
    )
    add_custom_target(verify-qml
        COMMAND "${CMAKE_COMMAND}" -E env QT_QPA_PLATFORM=offscreen $<TARGET_FILE:OmegaMorph> --verify-qml
        DEPENDS OmegaMorph
        USES_TERMINAL
    )

    # Use the runner exported by the exact Qt package selected above. A PATH
    # fallback can silently execute an older Qt and invalidate the QML evidence.
    add_test(NAME omegamorph_qml_quick
        COMMAND Qt6::qmltestrunner
            -platform offscreen
            -input "${CMAKE_CURRENT_SOURCE_DIR}/tests/qml"
            -import "${CMAKE_CURRENT_SOURCE_DIR}/tests/qml/imports"
    )
    set_tests_properties(omegamorph_qml_quick PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_CONTROLS_STYLE=Basic"
        TIMEOUT 600
    )
    add_test(NAME omegamorph_recovery_qml
        COMMAND Qt6::qmltestrunner
            -platform offscreen
            -input "${CMAKE_CURRENT_SOURCE_DIR}/tests/recovery_qml/tst_recovery.qml"
            -import "${CMAKE_CURRENT_SOURCE_DIR}/tests/recovery_qml/imports"
    )
    set_tests_properties(omegamorph_recovery_qml PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_CONTROLS_STYLE=Basic"
        TIMEOUT 45
    )

    file(GLOB_RECURSE OMEGAMORPH_LINT_QML_FILES CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/qml/*.qml"
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/qml/*.qml"
    )
    get_target_property(QT6_QMLTESTRUNNER_BIN Qt6::qmltestrunner IMPORTED_LOCATION)
    get_filename_component(QT6_QML_TOOLS_DIR "${QT6_QMLTESTRUNNER_BIN}" DIRECTORY)
    find_program(QMLLINT_EXECUTABLE NAMES qmllint HINTS "${QT6_QML_TOOLS_DIR}")
    if(QMLLINT_EXECUTABLE)
        add_test(NAME omegamorph_qmllint
            COMMAND "${QMLLINT_EXECUTABLE}"
                -I "${CMAKE_CURRENT_SOURCE_DIR}/tests/qml/imports"
                ${OMEGAMORPH_LINT_QML_FILES}
        )
        set_tests_properties(omegamorph_qmllint PROPERTIES
            TIMEOUT 300
        )
    endif()

    add_test(NAME omegamorph_configure_regression
        COMMAND "${CMAKE_COMMAND}"
            "-DOMEGAMORPH_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
            "-DOMEGAMORPH_TEST_ROOT=${CMAKE_CURRENT_BINARY_DIR}/configure-regressions"
            "-DOMEGAMORPH_QT6_DIR=${Qt6_DIR}"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/ConfigureRegressions.cmake"
    )
    set_tests_properties(omegamorph_configure_regression PROPERTIES
        LABELS "configure"
        RUN_SERIAL TRUE
        TIMEOUT 900
    )

    find_package(Python3 COMPONENTS Interpreter REQUIRED)
    add_test(NAME omegamorph_install_layout_configure
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/check_install_layout.py"
            --source "${CMAKE_CURRENT_SOURCE_DIR}"
            --build-root "${CMAKE_BINARY_DIR}/configure-install-layout"
    )
    set_tests_properties(omegamorph_install_layout_configure PROPERTIES
        LABELS "configure"
        RUN_SERIAL TRUE
        TIMEOUT 900
    )

    add_test(NAME omegamorph_packaging_metadata
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/check_packaging.py"
            --root "${CMAKE_CURRENT_SOURCE_DIR}"
    )
    add_test(NAME omegamorph_packaging_metadata_selftest
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/check_packaging.py" --selftest
    )
    set_tests_properties(
        omegamorph_packaging_metadata
        omegamorph_packaging_metadata_selftest
        PROPERTIES LABELS "packaging" TIMEOUT 120
    )
    add_test(NAME omegamorph_android_packaging_static
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/check_android_packaging.py"
            --root "${CMAKE_CURRENT_SOURCE_DIR}"
            --work-dir "${CMAKE_CURRENT_BINARY_DIR}/android-packaging-static"
            --selftest
    )
    set_tests_properties(omegamorph_android_packaging_static PROPERTIES
        LABELS "packaging;android;static"
        RUN_SERIAL TRUE
        TIMEOUT 120
    )
    add_test(NAME omegamorph_ios_packaging_static
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/packaging/ios/validate.py"
            selftest
    )
    set_tests_properties(omegamorph_ios_packaging_static PROPERTIES
        ENVIRONMENT
            "OMEGAMORPH_IOS_SELFTEST_WORK=${CMAKE_CURRENT_BINARY_DIR}/ios-packaging-static;QT_QPA_PLATFORM=offscreen;QT_QUICK_CONTROLS_STYLE=Basic"
        LABELS "packaging;ios;static"
        RUN_SERIAL TRUE
        TIMEOUT 120
    )

    if(UNIX)
        add_test(NAME omegamorph_package_runtime_selftest
            COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/package_runtime_integration.py"
                --selftest
        )
        set_tests_properties(omegamorph_package_runtime_selftest PROPERTIES
            LABELS "packaging"
            TIMEOUT 120
        )
    endif()

    # This is an actual Linux package/relocation/startup test, not a synthetic
    # package check. It is registered only where its target executable, local
    # SDK, Qt qmake, and product-scheme package contract are all meaningful.
    if(OMEGAMORPH_ENABLE_DECART_SDK
        AND CMAKE_SYSTEM_NAME STREQUAL "Linux"
        AND NOT CMAKE_CROSSCOMPILING)
        if(NOT TARGET Qt6::qmake)
            message(FATAL_ERROR
                "The selected Qt 6.12 installation must provide Qt6::qmake for "
                "the native Linux package runtime test")
        endif()
        if(NOT IS_DIRECTORY "${DECART_LIVEKIT_LOCAL_DIR}")
            message(FATAL_ERROR
                "The native Linux package runtime test requires the validated "
                "DECART_LIVEKIT_LOCAL_DIR used by this build")
        endif()
        if(NOT "${OMEGAMORPH_PRODUCT_URI_SCHEME}" STREQUAL ""
            AND OMEGAMORPH_PRODUCT_ID_LENGTH LESS 64)
            add_test(NAME omegamorph_package_runtime
                COMMAND "${Python3_EXECUTABLE}"
                    "${CMAKE_CURRENT_SOURCE_DIR}/tests/package_runtime_integration.py"
                    --root "${CMAKE_CURRENT_SOURCE_DIR}"
                    --build-dir "${CMAKE_BINARY_DIR}"
                    --livekit-dir "${DECART_LIVEKIT_LOCAL_DIR}"
                    --output-dir "${CMAKE_BINARY_DIR}/package-runtime"
                    --qmake "$<TARGET_FILE:Qt6::qmake>"
            )
            set_tests_properties(omegamorph_package_runtime PROPERTIES
                ENVIRONMENT
                    "OMEGAMORPH_PRODUCT_ID=${OMEGAMORPH_PRODUCT_ID};REQUIRE_LIVEKIT=1;QT_QPA_PLATFORM=offscreen;QT_QUICK_CONTROLS_STYLE=Basic"
                LABELS "packaging;runtime;linux"
                RUN_SERIAL TRUE
                TIMEOUT 900
            )
        else()
            message(STATUS
                "Not registering omegamorph_package_runtime: the standalone Linux "
                "package runtime contract requires a URI-safe product scheme of "
                "1-63 characters; configured id '${OMEGAMORPH_PRODUCT_ID}' does not "
                "meet that package-specific constraint")
        endif()
    endif()
    if(OMEGAMORPH_ENABLE_CPACK)
        add_test(NAME omegamorph_cpack_runtime
            COMMAND "${Python3_EXECUTABLE}"
                "${CMAKE_CURRENT_SOURCE_DIR}/tests/package_runtime_integration.py"
                --cpack
                --root "${CMAKE_CURRENT_SOURCE_DIR}"
                --build-dir "${CMAKE_BINARY_DIR}"
                --output-dir "${CMAKE_BINARY_DIR}/cpack-runtime"
        )
        set_tests_properties(omegamorph_cpack_runtime PROPERTIES
            ENVIRONMENT
                "OMEGAMORPH_PRODUCT_ID=${OMEGAMORPH_PRODUCT_ID};REQUIRE_LIVEKIT=1;QT_QPA_PLATFORM=offscreen;QT_QUICK_CONTROLS_STYLE=Basic"
            LABELS "packaging;runtime;linux;cpack"
            RUN_SERIAL TRUE
            TIMEOUT 1200
        )
    endif()
endif()

if(BUILD_TESTING AND UNIX AND NOT APPLE AND NOT ANDROID AND NOT OMEGAMORPH_HAVE_LIBSECRET)
    get_property(OMEGAMORPH_REGISTERED_TESTS DIRECTORY PROPERTY TESTS)
    if(OMEGAMORPH_REGISTERED_TESTS)
        set_property(TEST ${OMEGAMORPH_REGISTERED_TESTS} APPEND PROPERTY ENVIRONMENT
            "DBUS_SESSION_BUS_ADDRESS=unix:path=${CMAKE_CURRENT_BINARY_DIR}/omegamorph-no-secret-service.sock")
    endif()
endif()

if(OMEGAMORPH_ENABLE_DECART_SDK AND BUILD_TESTING AND NOT ANDROID AND NOT IOS)
    foreach(OMEGAMORPH_TEST_TARGET
        OmegaMorph_smoke_test
        OmegaMorph_decart_capture_remediation_test
        OmegaMorph_preset_filter_remediation_test
        OmegaMorph_license_secret_remediation_test
        OmegaMorph_update_url_remediation_test
        OmegaMorph_recovery_remediation_test
        OmegaMorph_frontend_integration_test
        OmegaMorph_stage5_platform_integration_test
        OmegaMorph_settings_securestore_integration_test
        OmegaMorph_account_services_integration_test
        OmegaMorph_auth_session_integration_test
        OmegaMorph_model_registry_integration_test
        OmegaMorph_realtime_signaling_integration_test
        OmegaMorph_balance_websocket_integration_test
        OmegaMorph_preset_sync_integration_test
        OmegaMorph_preset_model_integration_test
        OmegaMorph_usage_model_integration_test
        OmegaMorph_media_controller_integration_test
        OmegaMorph_session_controller_integration_test
        OmegaMorph_api_client_integration_test
        OmegaMorph_billing_model_integration_test
        OmegaMorph_license_controller_integration_test
        OmegaMorph_memory_stress_integration_test
        OmegaMorph_api_failure_integration_test
        OmegaMorph_persistence_stress_integration_test
        OmegaMorph_performance_regression_test
    )
        if(TARGET ${OMEGAMORPH_TEST_TARGET})
            decart_copy_livekit_runtime(${OMEGAMORPH_TEST_TARGET})
        endif()
    endforeach()
endif()

include(GNUInstallDirs)

# Install and CPack trees are deliberately prefix-relative so that Qt, QML, and
# LiveKit stay relocatable. Native mobile packages use their own IDE/tooling and
# the metadata wired above, not a desktop CPack archive.
set(OMEGAMORPH_RELOCATABLE_INSTALL_LAYOUT ON)
foreach(OMEGAMORPH_INSTALL_DIR IN ITEMS
    CMAKE_INSTALL_BINDIR
    CMAKE_INSTALL_LIBDIR
    CMAKE_INSTALL_LIBEXECDIR
    CMAKE_INSTALL_DATADIR)
    set(OMEGAMORPH_INSTALL_VALUE "${${OMEGAMORPH_INSTALL_DIR}}")
    string(REPLACE "\\" "/" OMEGAMORPH_INSTALL_VALUE "${OMEGAMORPH_INSTALL_VALUE}")
    if(OMEGAMORPH_INSTALL_VALUE STREQUAL ""
        OR IS_ABSOLUTE "${OMEGAMORPH_INSTALL_VALUE}"
        OR OMEGAMORPH_INSTALL_VALUE MATCHES "^[A-Za-z]:/")
        set(OMEGAMORPH_RELOCATABLE_INSTALL_LAYOUT OFF)
    else()
        cmake_path(NORMAL_PATH OMEGAMORPH_INSTALL_VALUE)
        if(OMEGAMORPH_INSTALL_VALUE MATCHES "^\\.\\.(/|$)")
            set(OMEGAMORPH_RELOCATABLE_INSTALL_LAYOUT OFF)
        endif()
    endif()
endforeach()
if(OMEGAMORPH_ENABLE_CPACK)
    if(ANDROID OR IOS)
        message(FATAL_ERROR
            "OMEGAMORPH_ENABLE_CPACK is desktop-only. Build/sign Android or iOS with "
            "their native Qt deployment flow and packaging metadata instead.")
    elseif(NOT WIN32 AND NOT APPLE AND NOT UNIX)
        message(FATAL_ERROR
            "CPack is not configured for target platform '${CMAKE_SYSTEM_NAME}'. "
            "Use a validated native packaging flow for this target.")
    endif()
    if(NOT OMEGAMORPH_RELOCATABLE_INSTALL_LAYOUT)
        message(FATAL_ERROR
            "CPack requires nonempty prefix-relative CMAKE_INSTALL_BINDIR, "
            "CMAKE_INSTALL_LIBDIR, CMAKE_INSTALL_LIBEXECDIR, and CMAKE_INSTALL_DATADIR "
            "values. Absolute and parent-escaping install destinations are not relocatable.")
    endif()
endif()

if(APPLE AND NOT IOS)
    set_target_properties(OmegaMorph PROPERTIES
        INSTALL_RPATH "@executable_path/../Frameworks")
elseif(UNIX AND NOT APPLE AND NOT ANDROID AND OMEGAMORPH_RELOCATABLE_INSTALL_LAYOUT)
    file(RELATIVE_PATH OMEGAMORPH_INSTALL_LIBDIR_FROM_BINDIR
        "/${CMAKE_INSTALL_LIBEXECDIR}" "/${CMAKE_INSTALL_LIBDIR}")
    set_target_properties(OmegaMorph PROPERTIES
        INSTALL_RPATH "$ORIGIN/${OMEGAMORPH_INSTALL_LIBDIR_FROM_BINDIR}")
endif()

if(UNIX AND NOT APPLE AND NOT ANDROID)
    set(OMEGAMORPH_RUNTIME_INSTALL_DIR "${CMAKE_INSTALL_LIBEXECDIR}")
else()
    set(OMEGAMORPH_RUNTIME_INSTALL_DIR "${CMAKE_INSTALL_BINDIR}")
endif()
install(TARGETS OmegaMorph
    BUNDLE DESTINATION .
    RUNTIME DESTINATION "${OMEGAMORPH_RUNTIME_INSTALL_DIR}"
    LIBRARY DESTINATION "${CMAKE_INSTALL_LIBDIR}"
)

if(UNIX AND NOT APPLE AND NOT ANDROID)
    set(OMEGAMORPH_LAUNCHER_FILE "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/omegamorph.sh")
    set(OMEGAMORPH_QT_CONF_FILE "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/qt.conf")

    # The checked-in launcher is correct for the standard bin/lib/libexec layout.
    # Generate equivalent files for other accepted prefix-relative layouts rather
    # than installing a launcher that still points at the default directories.
    foreach(OMEGAMORPH_LAUNCHER_DIR IN ITEMS BINDIR LIBDIR LIBEXECDIR)
        set(OMEGAMORPH_NORMALIZED_${OMEGAMORPH_LAUNCHER_DIR}
            "${CMAKE_INSTALL_${OMEGAMORPH_LAUNCHER_DIR}}")
        cmake_path(NORMAL_PATH OMEGAMORPH_NORMALIZED_${OMEGAMORPH_LAUNCHER_DIR})
    endforeach()
    if(OMEGAMORPH_RELOCATABLE_INSTALL_LAYOUT
        AND (NOT OMEGAMORPH_NORMALIZED_BINDIR STREQUAL "bin"
            OR NOT OMEGAMORPH_NORMALIZED_LIBDIR STREQUAL "lib"
            OR NOT OMEGAMORPH_NORMALIZED_LIBEXECDIR STREQUAL "libexec"))
        file(RELATIVE_PATH OMEGAMORPH_INSTALL_PREFIX_FROM_BINDIR
            "/${OMEGAMORPH_NORMALIZED_BINDIR}" "/")
        file(RELATIVE_PATH OMEGAMORPH_INSTALL_PREFIX_FROM_LIBEXECDIR
            "/${OMEGAMORPH_NORMALIZED_LIBEXECDIR}" "/")
        foreach(OMEGAMORPH_RELATIVE_PREFIX IN ITEMS
            OMEGAMORPH_INSTALL_PREFIX_FROM_BINDIR
            OMEGAMORPH_INSTALL_PREFIX_FROM_LIBEXECDIR)
            if("${${OMEGAMORPH_RELATIVE_PREFIX}}" STREQUAL "")
                set(${OMEGAMORPH_RELATIVE_PREFIX} ".")
            endif()
        endforeach()

        function(omegamorph_shell_single_quote value output_variable)
            string(REPLACE "'" "'\"'\"'" escaped_value "${value}")
            set(${output_variable} "'${escaped_value}'" PARENT_SCOPE)
        endfunction()
        omegamorph_shell_single_quote(
            "${OMEGAMORPH_INSTALL_PREFIX_FROM_BINDIR}" OMEGAMORPH_QUOTED_PREFIX_FROM_BINDIR)
        omegamorph_shell_single_quote(
            "${OMEGAMORPH_NORMALIZED_LIBDIR}" OMEGAMORPH_QUOTED_LIBDIR)
        omegamorph_shell_single_quote(
            "${OMEGAMORPH_NORMALIZED_LIBEXECDIR}" OMEGAMORPH_QUOTED_LIBEXECDIR)

        set(OMEGAMORPH_LAUNCHER_FILE
            "${CMAKE_CURRENT_BINARY_DIR}/omegamorph-install-launcher.sh")
        string(CONFIGURE [=[#!/usr/bin/env bash
# Relocatable launcher generated for the configured GNUInstallDirs layout.
set -euo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
ROOT="$(cd "$(dirname "$SELF")"/@OMEGAMORPH_QUOTED_PREFIX_FROM_BINDIR@ && pwd -P)"
OMEGAMORPH_LIBDIR=@OMEGAMORPH_QUOTED_LIBDIR@
OMEGAMORPH_LIBEXECDIR=@OMEGAMORPH_QUOTED_LIBEXECDIR@

export LD_LIBRARY_PATH="$ROOT/$OMEGAMORPH_LIBDIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export QT_PLUGIN_PATH="$ROOT/plugins"
export QML2_IMPORT_PATH="$ROOT/qml"
export QML_IMPORT_PATH="$ROOT/qml"

exec "$ROOT/$OMEGAMORPH_LIBEXECDIR/OmegaMorph" "$@"
]=] OMEGAMORPH_LAUNCHER_CONTENT @ONLY)
        file(GENERATE OUTPUT "${OMEGAMORPH_LAUNCHER_FILE}"
            CONTENT "${OMEGAMORPH_LAUNCHER_CONTENT}")

        set(OMEGAMORPH_QT_CONF_FILE
            "${CMAKE_CURRENT_BINARY_DIR}/omegamorph-install-qt.conf")
        set(OMEGAMORPH_QT_CONF_CONTENT "[Paths]\n")
        string(APPEND OMEGAMORPH_QT_CONF_CONTENT
            "Prefix=${OMEGAMORPH_INSTALL_PREFIX_FROM_LIBEXECDIR}\n"
            "Libraries=${OMEGAMORPH_NORMALIZED_LIBDIR}\n"
            "Plugins=plugins\n"
            "Qml2Imports=qml\n")
        file(GENERATE OUTPUT "${OMEGAMORPH_QT_CONF_FILE}"
            CONTENT "${OMEGAMORPH_QT_CONF_CONTENT}")
    endif()

    install(PROGRAMS "${OMEGAMORPH_LAUNCHER_FILE}"
        DESTINATION "${CMAKE_INSTALL_BINDIR}"
        RENAME omegamorph
    )
    install(FILES "${OMEGAMORPH_QT_CONF_FILE}"
        DESTINATION "${CMAKE_INSTALL_LIBEXECDIR}"
        RENAME qt.conf
    )
    set(OMEGAMORPH_DESKTOP_TEMPLATE
        "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/omegamorph.desktop.in")
    if(NOT EXISTS "${OMEGAMORPH_DESKTOP_TEMPLATE}")
        message(FATAL_ERROR
            "Missing desktop-entry template: ${OMEGAMORPH_DESKTOP_TEMPLATE}. "
            "Install and CPack trees must declare the configured product scheme.")
    endif()
    set(OMEGAMORPH_MIMETYPE "x-scheme-handler/omegamorph")
    if(NOT "${OMEGAMORPH_PRODUCT_URI_SCHEME}" STREQUAL ""
        AND NOT OMEGAMORPH_PRODUCT_URI_SCHEME STREQUAL "omegamorph")
        string(APPEND OMEGAMORPH_MIMETYPE
            ";x-scheme-handler/${OMEGAMORPH_PRODUCT_URI_SCHEME}")
    endif()
    set(OMEGAMORPH_INSTALL_DESKTOP_FILE
        "${CMAKE_CURRENT_BINARY_DIR}/omegamorph-install.desktop")
    # @ONLY prevents any other template text from being evaluated as a CMake
    # variable. The validated MIME value contains no quotes, whitespace, or
    # desktop-entry control characters and always has one omegamorph entry.
    configure_file("${OMEGAMORPH_DESKTOP_TEMPLATE}"
        "${OMEGAMORPH_INSTALL_DESKTOP_FILE}" @ONLY)
    install(FILES "${OMEGAMORPH_INSTALL_DESKTOP_FILE}"
        DESTINATION "${CMAKE_INSTALL_DATADIR}/applications"
        RENAME omegamorph.desktop
    )
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/omegamorph.svg")
        install(FILES packaging/linux/omegamorph.svg
            DESTINATION "${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps"
            RENAME omegamorph.svg
        )
    endif()
endif()

if(NOT ANDROID AND NOT IOS)
    if(APPLE)
        set(OMEGAMORPH_LICENSE_INSTALL_DIR "OmegaMorph.app/Contents/Resources/Licenses")
    elseif(WIN32)
        set(OMEGAMORPH_LICENSE_INSTALL_DIR "licenses")
    else()
        set(OMEGAMORPH_LICENSE_INSTALL_DIR "${CMAKE_INSTALL_DATADIR}/licenses/omegamorph")
    endif()
    function(omegamorph_install_third_party_license variable destination installed_name)
        if(NOT "${${variable}}" STREQUAL "" AND EXISTS "${${variable}}")
            install(FILES "${${variable}}"
                DESTINATION "${destination}"
                RENAME "${installed_name}"
            )
        elseif(OMEGAMORPH_ENABLE_CPACK)
            message(FATAL_ERROR
                "${variable} must name the ${installed_name} third-party notice. "
                "Packages cannot be produced without their required redistribution notices.")
        else()
            install(CODE
                "message(FATAL_ERROR \"${variable} is required before installing; set it and reconfigure.\")")
        endif()
    endfunction()
    set(OMEGAMORPH_QT_LICENSE_FILE "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/Qt.txt")
    set(OMEGAMORPH_OPENSSL_LICENSE_FILE "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/OpenSSL.txt")
    set(OMEGAMORPH_ICU_LICENSE_FILE "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/ICU.txt")
    omegamorph_install_third_party_license(
        OMEGAMORPH_QT_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" Qt.txt)
    omegamorph_install_third_party_license(
        OMEGAMORPH_OPENSSL_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" OpenSSL.txt)
    omegamorph_install_third_party_license(
        OMEGAMORPH_ICU_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" ICU.txt)
    install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/Qt"
        DESTINATION "${OMEGAMORPH_LICENSE_INSTALL_DIR}")
    if(OMEGAMORPH_HAVE_LIBSECRET)
        set(OMEGAMORPH_LIBSECRET_LICENSE_FILE
            "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/Libsecret.txt")
        set(OMEGAMORPH_LIBGCRYPT_LICENSE_FILE
            "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/Libgcrypt.txt")
        set(OMEGAMORPH_LIBGPG_ERROR_LICENSE_FILE
            "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/Libgpg-error.txt")
        omegamorph_install_third_party_license(
            OMEGAMORPH_LIBSECRET_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" Libsecret.txt)
        omegamorph_install_third_party_license(
            OMEGAMORPH_LIBGCRYPT_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" Libgcrypt.txt)
        omegamorph_install_third_party_license(
            OMEGAMORPH_LIBGPG_ERROR_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" Libgpg-error.txt)
    endif()
endif()

if(OMEGAMORPH_ENABLE_DECART_SDK AND NOT ANDROID AND NOT IOS)
    if(NOT OMEGAMORPH_LIVEKIT_RUNTIME_FILES)
        message(FATAL_ERROR
            "No LiveKit runtime files were resolved for this desktop realtime build. "
            "Check DECART_LIVEKIT_LOCAL_DIR and the target platform guards.")
    endif()
    if(WIN32)
        set(OMEGAMORPH_LIVEKIT_INSTALL_DIR "${CMAKE_INSTALL_BINDIR}")
    elseif(APPLE)
        set(OMEGAMORPH_LIVEKIT_INSTALL_DIR "OmegaMorph.app/Contents/Frameworks")
    else()
        # Keep the core and FFI libraries together: the pinned Linux core already
        # has an $ORIGIN runpath, and the application receives a matching lib RPATH.
        set(OMEGAMORPH_LIVEKIT_INSTALL_DIR "${CMAKE_INSTALL_LIBDIR}")
    endif()
    # install(FILES) has no FOLLOW_SYMLINK_CHAIN option. file(INSTALL) does,
    # and preserves versioned Unix soname chains as well as unversioned DLLs.
    foreach(OMEGAMORPH_LIVEKIT_RUNTIME_FILE IN LISTS OMEGAMORPH_LIVEKIT_RUNTIME_FILES)
        install(CODE
            "file(INSTALL [[${OMEGAMORPH_LIVEKIT_RUNTIME_FILE}]] DESTINATION \"\${CMAKE_INSTALL_PREFIX}/${OMEGAMORPH_LIVEKIT_INSTALL_DIR}\" FOLLOW_SYMLINK_CHAIN)")
    endforeach()

    set(OMEGAMORPH_NLOHMANN_LICENSE_FILE
        "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/nlohmann_json.txt")
    set(OMEGAMORPH_IXWEBSOCKET_LICENSE_FILE
        "${CMAKE_CURRENT_SOURCE_DIR}/packaging/linux/licenses/IXWebSocket.txt")
    omegamorph_install_third_party_license(
        OMEGAMORPH_DECART_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" Decart.txt)
    omegamorph_install_third_party_license(
        OMEGAMORPH_LIVEKIT_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" LiveKit.txt)
    omegamorph_install_third_party_license(
        OMEGAMORPH_NLOHMANN_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" nlohmann_json.txt)
    omegamorph_install_third_party_license(
        OMEGAMORPH_IXWEBSOCKET_LICENSE_FILE "${OMEGAMORPH_LICENSE_INSTALL_DIR}" IXWebSocket.txt)
endif()

if(NOT ANDROID AND NOT IOS)
    set(OMEGAMORPH_QT_DEPLOYMENT_SUPPORTED ON)
    set(OMEGAMORPH_QT_DEPLOYMENT_REASONS)
    if(NOT QT6_IS_SHARED_LIBS_BUILD)
        set(OMEGAMORPH_QT_DEPLOYMENT_SUPPORTED OFF)
        list(APPEND OMEGAMORPH_QT_DEPLOYMENT_REASONS "automatic deployment requires a shared Qt build")
    endif()
    if(CMAKE_CROSSCOMPILING AND UNIX AND NOT APPLE AND NOT WIN32)
        set(OMEGAMORPH_QT_DEPLOYMENT_SUPPORTED OFF)
        list(APPEND OMEGAMORPH_QT_DEPLOYMENT_REASONS
            "Qt's generic Unix deploy tool cannot inspect a cross-compiled target on this host")
    endif()
    if(NOT OMEGAMORPH_RELOCATABLE_INSTALL_LAYOUT)
        set(OMEGAMORPH_QT_DEPLOYMENT_SUPPORTED OFF)
        list(APPEND OMEGAMORPH_QT_DEPLOYMENT_REASONS "Qt deployment requires prefix-relative install directories")
    endif()

    string(JOIN "; " OMEGAMORPH_QT_DEPLOYMENT_REASON ${OMEGAMORPH_QT_DEPLOYMENT_REASONS})
    if(OMEGAMORPH_QT_DEPLOYMENT_SUPPORTED AND UNIX AND NOT APPLE)
        # patchelf is a native, supported generic-Unix deployment dependency,
        # not a build/test, Android, static-Qt, or cross-compile prerequisite.
        set(QT_DEPLOY_USE_PATCHELF ON)
        find_program(QT_DEPLOY_PATCHELF_EXECUTABLE NAMES patchelf REQUIRED)
    endif()

    if(NOT OMEGAMORPH_QT_DEPLOYMENT_SUPPORTED)
        if(OMEGAMORPH_ENABLE_CPACK)
            message(FATAL_ERROR
                "Refusing a package without automatic Qt/QML deployment: "
                "${OMEGAMORPH_QT_DEPLOYMENT_REASON}. Use a native shared-Qt build or a "
                "validated platform-specific package instead.")
        else()
            message(WARNING
                "Qt/QML runtime deployment is disabled for this install tree: "
                "${OMEGAMORPH_QT_DEPLOYMENT_REASON}. The application can still be built, "
                "but the install tree needs a separately validated runtime layout.")
        endif()
    endif()

    set(QT_DEPLOY_BIN_DIR "${OMEGAMORPH_RUNTIME_INSTALL_DIR}")
    if(WIN32)
        set(QT_DEPLOY_LIB_DIR "${CMAKE_INSTALL_BINDIR}")
    else()
        set(QT_DEPLOY_LIB_DIR "${CMAKE_INSTALL_LIBDIR}")
    endif()
    set(QT_DEPLOY_LIBEXEC_DIR "${CMAKE_INSTALL_LIBEXECDIR}")
    set(QT_DEPLOY_PLUGINS_DIR "plugins")
    set(QT_DEPLOY_QML_DIR "qml")
    set(QT_DEPLOY_TRANSLATIONS_DIR "${CMAKE_INSTALL_DATADIR}/qt6/translations")
    set(OMEGAMORPH_DEPLOY_OPTIONS INCLUDE_PLUGINS qoffscreen)
    if(NOT OMEGAMORPH_QT_DEPLOYMENT_SUPPORTED)
        list(APPEND OMEGAMORPH_DEPLOY_OPTIONS NO_UNSUPPORTED_PLATFORM_ERROR)
    endif()
    qt_generate_deploy_qml_app_script(
        TARGET OmegaMorph
        OUTPUT_SCRIPT OMEGAMORPH_DEPLOY_SCRIPT
        ${OMEGAMORPH_DEPLOY_OPTIONS}
    )
    install(CODE "set(QT_DEPLOY_BIN_DIR \"${OMEGAMORPH_RUNTIME_INSTALL_DIR}\")
set(QT_DEPLOY_LIB_DIR \"${QT_DEPLOY_LIB_DIR}\")
set(QT_DEPLOY_LIBEXEC_DIR \"${QT_DEPLOY_LIBEXEC_DIR}\")
set(QT_DEPLOY_PLUGINS_DIR \"${QT_DEPLOY_PLUGINS_DIR}\")
set(QT_DEPLOY_QML_DIR \"${QT_DEPLOY_QML_DIR}\")
set(QT_DEPLOY_TRANSLATIONS_DIR \"${QT_DEPLOY_TRANSLATIONS_DIR}\")"
    )
    install(SCRIPT "${OMEGAMORPH_DEPLOY_SCRIPT}")
    install(SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/cmake/ScrubRuntimePaths.cmake")
endif()

if(OMEGAMORPH_ENABLE_CPACK)
    if(NOT CPACK_GENERATOR)
        if(WIN32)
            set(CPACK_GENERATOR "ZIP")
        elseif(APPLE)
            set(CPACK_GENERATOR "DragNDrop")
        else()
            set(CPACK_GENERATOR "TGZ")
        endif()
    endif()
    set(CPACK_PACKAGE_NAME "OmegaMorph")
    set(CPACK_PACKAGE_VENDOR "OmegaMorph")
    set(CPACK_PACKAGE_VERSION "${PROJECT_VERSION}")
    set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "OmegaMorph native Qt desktop client")
    set(CPACK_PACKAGE_DIRECTORY "${CMAKE_BINARY_DIR}/packages")
    set(CPACK_PACKAGE_FILE_NAME
        "OmegaMorph-${PROJECT_VERSION}-${CMAKE_SYSTEM_NAME}-${CMAKE_SYSTEM_PROCESSOR}")
    set(CPACK_PACKAGE_CHECKSUM "SHA256")
    set(CPACK_INCLUDE_TOPLEVEL_DIRECTORY ON)
    set(CPACK_THREADS 1)
    if(APPLE)
        set(CPACK_DMG_VOLUME_NAME "OmegaMorph")
    endif()
    set(CPACK_PROJECT_CONFIG_FILE
        "${CMAKE_CURRENT_SOURCE_DIR}/cmake/CPackProjectConfig.cmake")
    if(NOT EXISTS "${CPACK_PROJECT_CONFIG_FILE}")
        message(FATAL_ERROR "Missing reproducible CPack project configuration: ${CPACK_PROJECT_CONFIG_FILE}")
    endif()
    include(CPack)
endif()
