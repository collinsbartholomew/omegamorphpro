cmake_minimum_required(VERSION 3.25)
project(LiveMorph VERSION 1.0.0 LANGUAGES CXX)

set(LIVEMORPH_ENV_FILE "${CMAKE_CURRENT_SOURCE_DIR}/.env" CACHE FILEPATH "Frontend build environment file")
if(NOT EXISTS "${LIVEMORPH_ENV_FILE}")
    message(FATAL_ERROR "Missing frontend env file: ${LIVEMORPH_ENV_FILE}. Copy .env.example to .env and set LIVEMORPH_API_URL before compiling.")
endif()
file(STRINGS "${LIVEMORPH_ENV_FILE}" LIVEMORPH_API_URL_LINES REGEX "^[ \t]*(export[ \t]+)?LIVEMORPH_API_URL[ \t]*=")
list(LENGTH LIVEMORPH_API_URL_LINES LIVEMORPH_API_URL_LINE_COUNT)
if(NOT LIVEMORPH_API_URL_LINE_COUNT EQUAL 1)
    message(FATAL_ERROR "${LIVEMORPH_ENV_FILE} must define LIVEMORPH_API_URL exactly once")
endif()
string(REGEX REPLACE "^[^=]*=" "" LIVEMORPH_API_BASE_URL "${LIVEMORPH_API_URL_LINES}")
string(REGEX REPLACE "[ \t]+#.*$" "" LIVEMORPH_API_BASE_URL "${LIVEMORPH_API_BASE_URL}")
string(STRIP "${LIVEMORPH_API_BASE_URL}" LIVEMORPH_API_BASE_URL)
string(REGEX REPLACE "^[\"']" "" LIVEMORPH_API_BASE_URL "${LIVEMORPH_API_BASE_URL}")
string(REGEX REPLACE "[\"']$" "" LIVEMORPH_API_BASE_URL "${LIVEMORPH_API_BASE_URL}")
if(LIVEMORPH_API_BASE_URL STREQUAL ""
    OR NOT LIVEMORPH_API_BASE_URL MATCHES "^https?://([A-Za-z0-9.-]+|\\[[0-9A-Fa-f:.]+\\])(:[0-9]+)?/?$"
    OR LIVEMORPH_API_BASE_URL MATCHES "[\"'\\\\]")
    message(FATAL_ERROR "LIVEMORPH_API_URL in ${LIVEMORPH_ENV_FILE} must be an absolute HTTP(S) API origin with no credentials, non-root path, query, fragment, or trailing whitespace")
endif()
if(LIVEMORPH_API_BASE_URL MATCHES ":([0-9]+)(/)?$")
    set(LIVEMORPH_API_PORT "${CMAKE_MATCH_1}")
    if(LIVEMORPH_API_PORT EQUAL 0 OR LIVEMORPH_API_PORT GREATER 65535)
        message(FATAL_ERROR "LIVEMORPH_API_URL port must be between 1 and 65535")
    endif()
endif()
if(LIVEMORPH_API_BASE_URL MATCHES "\\[([0-9A-Fa-f:.]+)\\]")
    set(LIVEMORPH_IPV6 "${CMAKE_MATCH_1}")
    if(LIVEMORPH_IPV6 MATCHES ":::")
        message(FATAL_ERROR "LIVEMORPH_API_URL contains an invalid IPv6 host")
    endif()
    string(REGEX REPLACE "[^:]" "" LIVEMORPH_IPV6_COLONS "${LIVEMORPH_IPV6}")
    string(LENGTH "${LIVEMORPH_IPV6_COLONS}" LIVEMORPH_IPV6_COLON_COUNT)
    if(LIVEMORPH_IPV6_COLON_COUNT EQUAL 0 OR LIVEMORPH_IPV6_COLON_COUNT GREATER 7)
        message(FATAL_ERROR "LIVEMORPH_API_URL contains an invalid IPv6 host")
    endif()
    if(LIVEMORPH_IPV6_COLON_COUNT LESS 7 AND NOT LIVEMORPH_IPV6 MATCHES "::")
        message(FATAL_ERROR "LIVEMORPH_API_URL contains an invalid IPv6 host")
    endif()
endif()
if(LIVEMORPH_API_BASE_URL MATCHES "\\.\\.")
    message(FATAL_ERROR "LIVEMORPH_API_URL contains an empty hostname label")
endif()
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${LIVEMORPH_ENV_FILE}")
message(STATUS "LiveMorph API env file: ${LIVEMORPH_ENV_FILE}")
message(STATUS "LiveMorph API base URL: ${LIVEMORPH_API_BASE_URL}")
add_compile_definitions(LIVEMORPH_API_BASE_URL="${LIVEMORPH_API_BASE_URL}")

# NOTE: there is deliberately NO Flutterwave encryption key in this build.
# Card encryption is a backend concern: the merchant key lives only in the
# server environment (FLUTTERWAVE_ENCRYPTION_KEY in backend/.env) and the card
# rail is offered only when the backend advertises the "flutterwave" provider.
# Shipping any key material in a client binary is never acceptable.

# Runtime translation is configurable only while configuring the build. Never
# accept URL userinfo, a query, or a fragment: besides making endpoint behavior
# ambiguous, those are common places for keys that must not be embedded or log.
set(_LIVEMORPH_TRANSLATE_ENDPOINT "https://clients5.google.com/translate_a/t")
if(DEFINED ENV{LIVEMORPH_TRANSLATE_URL} AND NOT "$ENV{LIVEMORPH_TRANSLATE_URL}" STREQUAL "")
    set(_LIVEMORPH_TRANSLATE_ENDPOINT "$ENV{LIVEMORPH_TRANSLATE_URL}")
elseif(DEFINED LIVEMORPH_TRANSLATE_ENDPOINT AND NOT "${LIVEMORPH_TRANSLATE_ENDPOINT}" STREQUAL "")
    # Preserve the validated choice across automatic CMake reconfigures, which
    # do not inherit the shell environment used for the initial injection.
    set(_LIVEMORPH_TRANSLATE_ENDPOINT "${LIVEMORPH_TRANSLATE_ENDPOINT}")
endif()
string(LENGTH "${_LIVEMORPH_TRANSLATE_ENDPOINT}" _LIVEMORPH_TRANSLATE_LENGTH)
if(_LIVEMORPH_TRANSLATE_LENGTH GREATER 2048
    OR NOT _LIVEMORPH_TRANSLATE_ENDPOINT MATCHES "^https?://([A-Za-z0-9.-]+|\\[[0-9A-Fa-f:.]+\\])(:[0-9]+)?/[A-Za-z0-9._~/%+-]*$"
    OR _LIVEMORPH_TRANSLATE_ENDPOINT MATCHES "/(\\.\\.?)(/|$)"
    OR _LIVEMORPH_TRANSLATE_ENDPOINT MATCHES "\\.\\.")
    message(FATAL_ERROR "LIVEMORPH_TRANSLATE_URL must be an HTTPS absolute path with no credentials, query, fragment, or dot segments (HTTP is loopback-only)")
endif()
if(_LIVEMORPH_TRANSLATE_ENDPOINT MATCHES "^http://"
    AND NOT _LIVEMORPH_TRANSLATE_ENDPOINT MATCHES "^http://(localhost|127\\.0\\.0\\.1|\\[::1\\])(:[0-9]+)?/")
    message(FATAL_ERROR "Plaintext LIVEMORPH_TRANSLATE_URL is allowed only for localhost, 127.0.0.1, or [::1]")
endif()
if(_LIVEMORPH_TRANSLATE_ENDPOINT MATCHES "^https?://[^/]*:([0-9]+)/")
    set(_LIVEMORPH_TRANSLATE_PORT "${CMAKE_MATCH_1}")
    if(_LIVEMORPH_TRANSLATE_PORT EQUAL 0 OR _LIVEMORPH_TRANSLATE_PORT GREATER 65535)
        message(FATAL_ERROR "LIVEMORPH_TRANSLATE_URL port must be between 1 and 65535")
    endif()
endif()
set(LIVEMORPH_TRANSLATE_ENDPOINT "${_LIVEMORPH_TRANSLATE_ENDPOINT}" CACHE INTERNAL
    "Validated, non-secret build-time translation endpoint" FORCE)
# Deliberately do not print the configured endpoint. The validated value is
# compiled into CommonI18n; process-launch environment variables cannot change it.
add_compile_definitions(LIVEMORPH_TRANSLATE_ENDPOINT="${LIVEMORPH_TRANSLATE_ENDPOINT}")

if(POLICY QTP0004)
    cmake_policy(SET QTP0004 NEW)
endif()

# Defines BUILD_TESTING (default ON) and calls enable_testing(), so `ctest`
# works and the smoke-test target is built by default.
include(CTest)
if(NOT BUILD_TESTING)
    message(FATAL_ERROR "BUILD_TESTING must be ON for LiveMorph verification")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
set(CMAKE_AUTOUIC ON)
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)

find_package(Qt6 6.5 REQUIRED COMPONENTS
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
    OpenGL
    Multimedia
    Network
    WebSockets
    Concurrent
    Svg
)

if(BUILD_TESTING)
    find_package(Qt6 6.5 REQUIRED COMPONENTS Test)
endif()

find_package(Qt6 6.5 COMPONENTS LinguistTools QUIET)

qt_standard_project_setup(REQUIRES 6.5)

option(LIVEMORPH_ENABLE_DECART_SDK "Build the official Decart C++ LiveKit transport" ON)
set(DECART_LIVEKIT_LOCAL_DIR "" CACHE PATH "Compatibility-tested LiveKit C++ SDK install prefix")
if(LIVEMORPH_ENABLE_DECART_SDK)
    if(NOT DECART_LIVEKIT_LOCAL_DIR)
        message(FATAL_ERROR "Set DECART_LIVEKIT_LOCAL_DIR to a compatibility-tested LiveKit C++ SDK prefix")
    endif()
    include(FetchContent)
    set(DECART_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
    set(DECART_BUILD_TESTS OFF CACHE BOOL "" FORCE)
    set(DECART_BUILD_REALTIME ON CACHE BOOL "" FORCE)
    FetchContent_Declare(decart
        GIT_REPOSITORY https://github.com/DecartAI/decart-cpp.git
        # v0.3.3 is an annotated tag; this is its peeled, immutable commit.
        # Full hashes cannot be combined reliably with a shallow clone.
        GIT_TAG b77b0819c071b1cc460852aabaa072e1ae1b5792
        GIT_SHALLOW FALSE)
    FetchContent_MakeAvailable(decart)
endif()

add_subdirectory(../common/gstpeer ${CMAKE_BINARY_DIR}/_gstpeer)
add_subdirectory(../common/streamserver ${CMAKE_BINARY_DIR}/_streamserver)
add_subdirectory(../common/i18n ${CMAKE_BINARY_DIR}/_i18n)

set(SOURCES
    src/main.cpp
    src/core/AppController.cpp
    src/core/AuthManager.cpp
    src/core/DeviceIdentity.cpp
    src/core/SecureStore.cpp
    src/core/SessionManager.cpp
    src/core/CameraManager.cpp
    src/core/RecordingManager.cpp
    src/core/MorphRecorder.cpp
    src/core/VirtualCameraHelper.cpp
    src/core/ConfigManager.cpp
    src/core/Notifier.cpp
    src/models/CharacterCatalogModel.cpp
    src/models/PresetModel.cpp
    src/services/BackendClient.cpp
    src/services/CardFieldValidation.cpp
    src/services/WebRtcSignalingClient.cpp
    src/services/DecartLiveKitSession.cpp
    src/services/DecartCppDriver.cpp
)

set(HEADERS
    src/core/AppController.h
    src/core/AuthManager.h
    src/core/DeviceIdentity.h
    src/core/SecureStore.h
    src/core/SessionManager.h
    src/core/CameraManager.h
    src/core/RecordingManager.h
    src/core/MorphRecorder.h
    ../common/ThreadLifetime.h
    src/core/VirtualCameraHelper.h
    src/core/ConfigManager.h
    src/core/Notifier.h
    src/models/CharacterCatalogModel.h
    src/models/PresetModel.h
    src/services/BackendClient.h
    src/services/CardFieldValidation.h
    src/services/WebRtcSignalingClient.h
    src/services/DecartLiveKitSession.h
    src/services/DecartCppDriver.h
)

qt_add_executable(LiveMorph
    WIN32 MACOSX_BUNDLE
    ${SOURCES}
    ${HEADERS}
)

# Windows executable icon: embeds the brand emblem as a Win32 icon resource.
if(WIN32)
    target_sources(LiveMorph PRIVATE resources/app.rc)
endif()

# Custom Info.plist so the omegarevelation:// URL scheme (OAuth/payment callbacks)
# is registered in the macOS bundle.
if(APPLE)
    set_target_properties(LiveMorph PROPERTIES
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/packaging/Info.plist")
endif()

# Release hardening (Linux ELF): PIE + full RELRO + stack protector + fortify.
# Windows gets equivalent linker flags where supported.
if(UNIX AND NOT APPLE)
    target_compile_options(LiveMorph PRIVATE
        $<$<CONFIG:Release,RelWithDebInfo>:-fstack-protector-strong;-D_FORTIFY_SOURCE=2;-fPIE>)
    target_link_options(LiveMorph PRIVATE
        $<$<CONFIG:Release,RelWithDebInfo>:-pie;-Wl,-z,relro,-z,now>)
elseif(WIN32)
    target_link_options(LiveMorph PRIVATE
        $<$<CONFIG:Release,RelWithDebInfo>:/DYNAMICBASE;/NXCOMPAT;/HIGHENTROPYVA>)
endif()

# Mark theme/constants as QML singletons (required for Colors/Theme/Constants)
set_source_files_properties(
    qml/theme/Colors.qml
    qml/theme/Theme.qml
    qml/constants/Constants.qml
    qml/PlatformSettings.qml
    PROPERTIES QT_QML_SINGLETON_TYPE TRUE
)
set_source_files_properties(
    qml/components/StyledScrollBar.qml
    qml/components/SettingsDrawer.qml
    qml/components/BuyCreditsDrawer.qml
    PROPERTIES QT_QML_SKIP_CACHEGEN TRUE
)

# Source QML dir path baked in for --dev hot-reload mode (loads QML from disk
# instead of the compiled qrc module, then reloads on file change).
# App version comes from project() so the binary, the title bar and the
# X-App-Version header can never drift apart.
target_compile_definitions(LiveMorph PRIVATE
    LIVEMORPH_APP_VERSION="${PROJECT_VERSION}")
# --dev is disabled by main.cpp under NDEBUG. Keep the source-tree path out of
# every non-Debug binary instead of leaving an unused development backdoor and
# disclosing the builder's filesystem layout in release artifacts.
target_compile_definitions(LiveMorph PRIVATE
    $<$<CONFIG:Debug>:LIVEMORPH_QML_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/qml">)
if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(LiveMorph PRIVATE
        $<$<CONFIG:RelWithDebInfo>:-ffile-prefix-map=${CMAKE_CURRENT_SOURCE_DIR}=./source;-ffile-prefix-map=${CMAKE_BINARY_DIR}=./build>)
endif()

qt_add_qml_module(LiveMorph
    URI LiveMorph
    VERSION 1.8.0
        QML_FILES
        qml/main.qml
        qml/theme/Theme.qml
        qml/theme/Colors.qml
        qml/constants/Constants.qml
        qml/components/TitleBar.qml
        qml/components/Spinner.qml
        qml/components/StyledScrollBar.qml
        qml/components/PrimaryButton.qml
        qml/components/SecondaryButton.qml
        qml/components/GhostButton.qml
        qml/components/TextField.qml
        qml/components/StatusPill.qml
        qml/components/Tooltip.qml
        qml/components/SegmentedControl.qml
        qml/components/Switch.qml
        qml/components/ConfirmDialog.qml
        qml/components/IconButton.qml
        qml/components/FocusRing.qml
        qml/components/NotificationCenter.qml
        qml/components/HelpDrawer.qml
        qml/components/SettingsDrawer.qml
        qml/components/BuyCreditsDrawer.qml
        qml/components/CheckoutSheet.qml
        qml/components/FlutterwaveCardForm.qml
        qml/components/NotificationToastHost.qml
        qml/components/PaymentInFlightBanner.qml
        qml/components/OnboardingTour.qml
        qml/components/WhatsNewModal.qml
        qml/components/ShortcutsSheet.qml
        qml/components/BrandingFooter.qml
        qml/components/Icon.qml
        qml/components/UploadConsentDialog.qml
        qml/components/Honeycomb.qml
        qml/components/Hexagon.qml
        qml/components/HexBadge.qml
        qml/components/HexSculpture.qml
        qml/components/BrandMark.qml
        qml/components/EmptyState.qml
        qml/components/SectionHeader.qml
        qml/components/CornerTicks.qml
        qml/PlatformSettings.qml
        qml/pages/AuthScreen.qml
        qml/pages/Dashboard.qml
        qml/pages/PreviewWindow.qml
        qml/pages/PopoutWindow.qml
        qml/dashboard/TopBar.qml
        qml/dashboard/StatusBar.qml
        qml/dashboard/StageFrame.qml
        qml/dashboard/MorphStage.qml
        qml/dashboard/InputPiP.qml
        qml/dashboard/ActionBar.qml
        qml/dashboard/WorkshopPanel.qml
        qml/dashboard/PresetGrid.qml
        qml/dashboard/CharacterCard.qml
        qml/dashboard/StageControls.qml
        qml/components/ToggleRow.qml
        qml/dashboard/CustomizeForm.qml

        qml/dashboard/PromptCommitBar.qml
        qml/screens/DownloadsScreen.qml
        qml/components/LockScreen.qml
    RESOURCES
        resources/resources.qrc
)

target_include_directories(LiveMorph PRIVATE src ../common)

target_link_libraries(LiveMorph PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Widgets
    Qt6::Qml
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::QuickDialogs2
    Qt6::QuickLayouts
    Qt6::QuickShapes
    Qt6::QuickTemplates2
    Qt6::OpenGL
    Qt6::Multimedia
    Qt6::Network
    Qt6::WebSockets
    Qt6::Concurrent
    Qt6::Svg
    GstRtcPeer
    StreamServer
    CommonI18n
)
if(LIVEMORPH_ENABLE_DECART_SDK)
    target_compile_definitions(LiveMorph PRIVATE LIVEMORPH_WITH_DECART=1)
    target_link_libraries(LiveMorph PRIVATE decart::decart)
    decart_copy_livekit_runtime(LiveMorph)
endif()

# Real AES-256-GCM for the Linux SecureStore file vault when OpenSSL is present
# (fails closed without it; legacy blobs remain readable).
if(UNIX AND NOT APPLE)
    find_package(OpenSSL REQUIRED)
    if(OpenSSL_FOUND)
        target_compile_definitions(LiveMorph PRIVATE LIVEMORPH_HAVE_OPENSSL)
        target_link_libraries(LiveMorph PRIVATE OpenSSL::Crypto)
    endif()
endif()

# Smoke tests — run with `ctest` (BUILD_TESTING defaults ON via include(CTest))
# or directly: QT_QPA_PLATFORM=offscreen ./bin/LiveMorph_smoke_test
# Self-contained components (catalog + presets models and Icon.qml) are
# exercised; full app integration requires the backend + GStreamer pipeline.
if(BUILD_TESTING)
    # Do not depend on a quota-limited global /tmp for catalogs/images. This is
    # test scratch space only; production paths and assertions are unchanged.
    set(_lm_test_tmp "${CMAKE_CURRENT_BINARY_DIR}/test-state/tmp")
    file(MAKE_DIRECTORY "${_lm_test_tmp}")
    add_executable(LiveMorph_smoke_test tests/smoke.cpp
        src/models/CharacterCatalogModel.cpp src/models/PresetModel.cpp)
    target_link_libraries(LiveMorph_smoke_test PRIVATE
        Qt6::Core Qt6::Gui Qt6::Test Qt6::Network Qt6::Qml Qt6::Quick Qt6::QuickShapes CommonI18n)
    target_include_directories(LiveMorph_smoke_test PRIVATE src ../common/i18n)
    add_test(NAME lm_smoke COMMAND LiveMorph_smoke_test)
    set_tests_properties(lm_smoke PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen;TMPDIR=${_lm_test_tmp}")

    # Lifecycle regressions use injected drivers. Compile the fallback transport
    # without the SDK define as well, so its public error contract is testable in
    # both SDK and no-SDK application builds.
    add_executable(LiveMorph_decart_livekit_session_lifecycle_test
        tests/decart_livekit_session_lifecycle.cpp
        src/services/DecartLiveKitSession.cpp
        src/services/DecartCppDriver.cpp)
    target_include_directories(LiveMorph_decart_livekit_session_lifecycle_test PRIVATE src)
    target_link_libraries(LiveMorph_decart_livekit_session_lifecycle_test PRIVATE
        Qt6::Core Qt6::Gui Qt6::Multimedia Qt6::Test)
    add_test(NAME lm_decart_livekit_session_lifecycle
        COMMAND LiveMorph_decart_livekit_session_lifecycle_test)
    set_tests_properties(lm_decart_livekit_session_lifecycle PROPERTIES
        TIMEOUT 30
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;NO_AT_BRIDGE=1;TMPDIR=${_lm_test_tmp}")

    add_executable(LiveMorph_frontend_integration_test
        tests/frontend_integration.cpp
        src/core/AppController.cpp
        src/core/AuthManager.cpp
        src/core/CameraManager.cpp
        src/core/ConfigManager.cpp
        src/core/DeviceIdentity.cpp
        src/core/SecureStore.cpp
        src/core/SessionManager.cpp
        src/core/RecordingManager.cpp
        src/core/MorphRecorder.cpp
        src/core/VirtualCameraHelper.cpp
        src/models/CharacterCatalogModel.cpp
        src/services/BackendClient.cpp
        src/services/CardFieldValidation.cpp
        src/services/WebRtcSignalingClient.cpp
        src/services/DecartLiveKitSession.cpp
        src/services/DecartCppDriver.cpp)
    target_link_libraries(LiveMorph_frontend_integration_test PRIVATE
        Qt6::Core Qt6::Gui Qt6::Widgets Qt6::Test Qt6::Network Qt6::WebSockets Qt6::Multimedia Qt6::Concurrent
        GstRtcPeer StreamServer)
    if(LIVEMORPH_ENABLE_DECART_SDK)
        target_compile_definitions(LiveMorph_frontend_integration_test PRIVATE LIVEMORPH_WITH_DECART=1)
        target_link_libraries(LiveMorph_frontend_integration_test PRIVATE decart::decart)
        decart_copy_livekit_runtime(LiveMorph_frontend_integration_test)
    endif()
    target_include_directories(LiveMorph_frontend_integration_test PRIVATE src ../common)
    target_compile_definitions(LiveMorph_frontend_integration_test PRIVATE
        LIVEMORPH_APP_VERSION="${PROJECT_VERSION}")
    if(OpenSSL_FOUND)
        target_compile_definitions(LiveMorph_frontend_integration_test PRIVATE LIVEMORPH_HAVE_OPENSSL)
        target_link_libraries(LiveMorph_frontend_integration_test PRIVATE OpenSSL::Crypto)
    endif()
    add_test(NAME lm_frontend_integration COMMAND LiveMorph_frontend_integration_test)
    set_tests_properties(lm_frontend_integration PROPERTIES
        TIMEOUT 600
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;TMPDIR=${_lm_test_tmp}")

    # Focused security regressions share the production frontend sources, but
    # not the integration test's main() or its mutable QSettings state.
    get_target_property(_lm_security_sources LiveMorph_frontend_integration_test SOURCES)
    list(REMOVE_ITEM _lm_security_sources tests/frontend_integration.cpp)
    add_executable(LiveMorph_security_remediation_test
        tests/security_remediation.cpp ${_lm_security_sources})
    target_link_libraries(LiveMorph_security_remediation_test PRIVATE
        Qt6::Core Qt6::Gui Qt6::Widgets Qt6::Test Qt6::Network Qt6::WebSockets Qt6::Multimedia Qt6::Concurrent
        GstRtcPeer StreamServer)
    if(LIVEMORPH_ENABLE_DECART_SDK)
        target_compile_definitions(LiveMorph_security_remediation_test PRIVATE LIVEMORPH_WITH_DECART=1)
        target_link_libraries(LiveMorph_security_remediation_test PRIVATE decart::decart)
        decart_copy_livekit_runtime(LiveMorph_security_remediation_test)
    endif()
    target_include_directories(LiveMorph_security_remediation_test PRIVATE src ../common)
    target_compile_definitions(LiveMorph_security_remediation_test PRIVATE
        LIVEMORPH_APP_VERSION="${PROJECT_VERSION}")
    if(OpenSSL_FOUND)
        target_compile_definitions(LiveMorph_security_remediation_test PRIVATE LIVEMORPH_HAVE_OPENSSL)
        target_link_libraries(LiveMorph_security_remediation_test PRIVATE OpenSSL::Crypto)
    endif()
    set(_lm_security_home "${CMAKE_CURRENT_BINARY_DIR}/test-state/security")
    file(MAKE_DIRECTORY "${_lm_security_home}/runtime")
    file(CHMOD "${_lm_security_home}/runtime" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
    add_test(NAME lm_security_remediation COMMAND LiveMorph_security_remediation_test)
    set_tests_properties(lm_security_remediation PROPERTIES
        TIMEOUT 180
        ENVIRONMENT "HOME=${_lm_security_home};XDG_CONFIG_HOME=${_lm_security_home}/config;XDG_DATA_HOME=${_lm_security_home}/data;XDG_CACHE_HOME=${_lm_security_home}/cache;XDG_RUNTIME_DIR=${_lm_security_home}/runtime;QT_QPA_PLATFORM=offscreen;QT_QUICK_CONTROLS_STYLE=Basic;NO_AT_BRIDGE=1;LANG=C;TMPDIR=${_lm_test_tmp}")

    # Camera/stage recovery regressions use a controllable capture backend and
    # loopback-only REST admission; no physical camera or external RTC is needed.
    add_executable(LiveMorph_camera_stage_recovery_test
        tests/camera_stage_recovery.cpp ${_lm_security_sources})
    target_link_libraries(LiveMorph_camera_stage_recovery_test PRIVATE
        Qt6::Core Qt6::Gui Qt6::Widgets Qt6::Test Qt6::Network Qt6::WebSockets Qt6::Multimedia Qt6::Concurrent
        GstRtcPeer StreamServer)
    if(LIVEMORPH_ENABLE_DECART_SDK)
        target_compile_definitions(LiveMorph_camera_stage_recovery_test PRIVATE LIVEMORPH_WITH_DECART=1)
        target_link_libraries(LiveMorph_camera_stage_recovery_test PRIVATE decart::decart)
        decart_copy_livekit_runtime(LiveMorph_camera_stage_recovery_test)
    endif()
    target_include_directories(LiveMorph_camera_stage_recovery_test PRIVATE src ../common)
    target_compile_definitions(LiveMorph_camera_stage_recovery_test PRIVATE
        LIVEMORPH_APP_VERSION="${PROJECT_VERSION}")
    if(OpenSSL_FOUND)
        target_compile_definitions(LiveMorph_camera_stage_recovery_test PRIVATE LIVEMORPH_HAVE_OPENSSL)
        target_link_libraries(LiveMorph_camera_stage_recovery_test PRIVATE OpenSSL::Crypto)
    endif()
    set(_lm_camera_test_home "${CMAKE_CURRENT_BINARY_DIR}/test-state/camera-recovery")
    file(MAKE_DIRECTORY "${_lm_camera_test_home}/runtime")
    file(CHMOD "${_lm_camera_test_home}/runtime" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
    add_test(NAME lm_camera_stage_recovery COMMAND LiveMorph_camera_stage_recovery_test)
    set_tests_properties(lm_camera_stage_recovery PROPERTIES
        TIMEOUT 60
        ENVIRONMENT "HOME=${_lm_camera_test_home};XDG_CONFIG_HOME=${_lm_camera_test_home}/config;XDG_DATA_HOME=${_lm_camera_test_home}/data;XDG_CACHE_HOME=${_lm_camera_test_home}/cache;XDG_RUNTIME_DIR=${_lm_camera_test_home}/runtime;QT_QPA_PLATFORM=offscreen;QT_QUICK_CONTROLS_STYLE=Basic;NO_AT_BRIDGE=1;LANG=C;TMPDIR=${_lm_test_tmp}")

    add_executable(LiveMorph_i18n_endpoint_test tests/i18n_endpoint_remediation.cpp)
    target_include_directories(LiveMorph_i18n_endpoint_test PRIVATE ../common/i18n)
    target_link_libraries(LiveMorph_i18n_endpoint_test PRIVATE
        Qt6::Core Qt6::Network Qt6::Test CommonI18n)
    add_test(NAME lm_i18n_endpoint COMMAND LiveMorph_i18n_endpoint_test)
    set_tests_properties(lm_i18n_endpoint PROPERTIES
        TIMEOUT 15
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;NO_AT_BRIDGE=1;LANG=C;TMPDIR=${_lm_test_tmp}")

    # Flutterwave v4 card-field validation (NO crypto, NO key material — the
    # merchant key lives only on the backend): Luhn/expiry/CVV codes and the
    # plaintext wire-shape normalization the order call posts.
    add_executable(LiveMorph_flutterwave_card_test tests/flutterwave_card.cpp
        src/services/CardFieldValidation.cpp)
    target_include_directories(LiveMorph_flutterwave_card_test PRIVATE src)
    target_link_libraries(LiveMorph_flutterwave_card_test PRIVATE Qt6::Core Qt6::Test)
    add_test(NAME lm_flutterwave_card COMMAND LiveMorph_flutterwave_card_test)
    set_tests_properties(lm_flutterwave_card PROPERTIES
        TIMEOUT 30
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;NO_AT_BRIDGE=1;LANG=C;TMPDIR=${_lm_test_tmp}")

    find_package(Python3 3.9 REQUIRED COMPONENTS Interpreter)
    add_test(NAME lm_binary_qml_path_audit
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/audit_qml_paths.py"
            --binary "$<TARGET_FILE:LiveMorph>"
            --source-dir "${CMAKE_CURRENT_SOURCE_DIR}"
            --build-dir "${CMAKE_BINARY_DIR}"
            --configuration "$<CONFIG>")
    set_tests_properties(lm_binary_qml_path_audit PROPERTIES TIMEOUT 30)
    if(CMAKE_BUILD_TYPE STREQUAL "Debug")
        add_test(NAME lm_dev_mode_probe
            COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/dev_mode_probe.py"
                --binary "$<TARGET_FILE:LiveMorph>" --timeout 60)
        set_tests_properties(lm_dev_mode_probe PROPERTIES TIMEOUT 90)
    endif()
endif()

if(LIVEMORPH_ENABLE_DECART_SDK)
    add_executable(LiveMorph_livekit_probe
        tests/livekit_probe.cpp
        src/services/DecartLiveKitSession.cpp
        src/services/DecartCppDriver.cpp)
    target_include_directories(LiveMorph_livekit_probe PRIVATE src ../common)
    target_compile_definitions(LiveMorph_livekit_probe PRIVATE LIVEMORPH_WITH_DECART=1)
    target_link_libraries(LiveMorph_livekit_probe PRIVATE decart::decart Qt6::Gui Qt6::Multimedia)
    decart_copy_livekit_runtime(LiveMorph_livekit_probe)
endif()

# Install
include(GNUInstallDirs)
install(TARGETS LiveMorph
    BUNDLE DESTINATION .
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR}
)

if(UNIX AND NOT APPLE)
    install(FILES packaging/livemorph.desktop
            DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
    install(FILES resources/assets/livemorph-icon.png
            DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/256x256/apps
            RENAME livemorph.png)
endif()



# ── i18n: English-only .ts for lupdate scanning + embedded catalog ─────
set(LIVEMORPH_TS_FILES
    ${CMAKE_CURRENT_SOURCE_DIR}/i18n/livemorph_en.ts
)

if(TARGET Qt6::lrelease OR Qt6LinguistTools_FOUND)
    qt_add_translations(LiveMorph
        TS_FILES ${LIVEMORPH_TS_FILES}
        RESOURCE_PREFIX "/i18n"
        # NOTE: -compress is an lrelease-only flag; lupdate rejects it and the
        # generated lupdate target would always fail. Keep lupdate options empty.
        LUPDATE_OPTIONS
    )
    message(STATUS "Qt LinguistTools: qt_add_translations enabled (English catalog only)")
else()
    message(WARNING "Qt LinguistTools not found — online translation will still work")
endif()

# Embed English .ts as resource for runtime string catalog parsing
qt_add_resources(LiveMorph "i18n_catalog"
    PREFIX "/i18n"
    FILES i18n/livemorph_en.ts
    BASE "i18n"
)

# ── Install + packaging ──────────────────────────────────────────────
# Raw archives and one-click CPack defaults used to ship only the executable.
# Packages are therefore opt-in and constrained to a DEB with explicit Qt and
# GStreamer dependencies plus a bundled, relocatable LiveKit runtime. Windows
# and macOS must use their verified deployment scripts instead of a partial
# CPack archive; enabling this option there fails at configure time.
option(LIVEMORPH_ENABLE_CPACK "Build dependency-complete native packages (Linux DEB)" OFF)
if(LIVEMORPH_ENABLE_CPACK)
    if(NOT UNIX OR APPLE)
        message(FATAL_ERROR "LIVEMORPH_ENABLE_CPACK is supported only for the dependency-complete Linux DEB path; use packaging/deploy-windows.ps1 or packaging/deploy-macos.sh")
    endif()
    set(CPACK_GENERATOR "DEB")
    set(CPACK_PACKAGE_NAME "LiveMorph")
    set(CPACK_PACKAGE_VENDOR "Omega Revelation PLC")
    set(CPACK_PACKAGE_VERSION "${PROJECT_VERSION}")
    set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "LiveMorph desktop — AI face morph by Omega Revelation PLC")
    set(CPACK_PACKAGE_CONTACT "support@omegarevelation.com")
    set(CPACK_RESOURCE_FILE_LICENSE "${CMAKE_CURRENT_SOURCE_DIR}/LICENSE")
    set(_lm_package_doc_dir "${CMAKE_INSTALL_DATADIR}/doc/livemorph")
    # Keep the upstream notices beside the binaries that contain their code.
    # Also provide Debian's conventional machine-readable copyright entry.
    install(FILES
        LICENSE
        packaging/licenses/Decart.txt
        packaging/licenses/LiveKit.txt
        DESTINATION "${_lm_package_doc_dir}")
    install(FILES LICENSE DESTINATION "${_lm_package_doc_dir}" RENAME copyright)
    if(LIVEMORPH_ENABLE_DECART_SDK)
        FetchContent_GetProperties(ixwebsocket)
        FetchContent_GetProperties(nlohmann_json)
        if(NOT EXISTS "${ixwebsocket_SOURCE_DIR}/LICENSE.txt"
            OR NOT EXISTS "${nlohmann_json_SOURCE_DIR}/LICENSE.MIT")
            message(FATAL_ERROR "CPack requires the bundled IXWebSocket and nlohmann/json license notices")
        endif()
        install(FILES "${ixwebsocket_SOURCE_DIR}/LICENSE.txt"
            DESTINATION "${_lm_package_doc_dir}" RENAME IXWebSocket.txt)
        install(FILES "${nlohmann_json_SOURCE_DIR}/LICENSE.MIT"
            DESTINATION "${_lm_package_doc_dir}" RENAME NlohmannJson.txt)
    endif()
    set(CPACK_PACKAGE_DIRECTORY "${CMAKE_BINARY_DIR}/packages")
    set(CPACK_DEBIAN_PACKAGE_MAINTAINER "LiveMorph")
    set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS OFF)
    set(CPACK_DEBIAN_COMPRESSION_TYPE "gzip")
    if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
        set(CPACK_DEBIAN_PACKAGE_ARCHITECTURE "amd64")
    elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64)$")
        set(CPACK_DEBIAN_PACKAGE_ARCHITECTURE "arm64")
    else()
        message(FATAL_ERROR "Set CPACK_DEBIAN_PACKAGE_ARCHITECTURE explicitly for this package architecture")
    endif()
    # Derive OpenSSL package requirements from the actual linked SONAMEs. An
    # app and a bundled SDK may legitimately need different OpenSSL majors.
    find_program(READELF_EXECUTABLE readelf REQUIRED)
    set(_lm_openssl_deb_dependencies)
    function(livemorph_append_openssl_deb_dependency library)
        if(NOT EXISTS "${library}")
            message(FATAL_ERROR "Cannot inspect OpenSSL linkage; library is missing")
        endif()
        execute_process(
            COMMAND "${READELF_EXECUTABLE}" -d "${library}"
            RESULT_VARIABLE _readelf_result
            OUTPUT_VARIABLE _dynamic
            ERROR_VARIABLE _readelf_error
            TIMEOUT 10)
        if(NOT _readelf_result EQUAL 0)
            message(FATAL_ERROR "readelf failed while deriving OpenSSL package dependencies: ${_readelf_error}")
        endif()
        set(_package)
        if(_dynamic MATCHES "lib(ssl|crypto)\\.so\\.1\\.1")
            set(_package "libssl1.1")
        elseif(_dynamic MATCHES "lib(ssl|crypto)\\.so\\.([0-9]+)")
            set(_major "${CMAKE_MATCH_2}")
            if(_major STREQUAL "3")
                set(_package "libssl3 | libssl3t64")
            else()
                set(_package "libssl${_major}")
            endif()
        endif()
        if(NOT _package STREQUAL "")
            set(_deps "${_lm_openssl_deb_dependencies}")
            list(APPEND _deps "${_package}")
            list(REMOVE_DUPLICATES _deps)
            set(_lm_openssl_deb_dependencies "${_deps}" PARENT_SCOPE)
        endif()
    endfunction()
    livemorph_append_openssl_deb_dependency("${OPENSSL_SSL_LIBRARY}")
    livemorph_append_openssl_deb_dependency("${OPENSSL_CRYPTO_LIBRARY}")

    set(_lm_qt_baseline "${Qt6_VERSION}")
    if(_lm_qt_baseline STREQUAL "")
        set(_lm_qt_baseline "${Qt6Core_VERSION}")
    endif()
    if(NOT _lm_qt_baseline MATCHES "^[0-9]+\\.[0-9]+\\.[0-9]+$")
        message(FATAL_ERROR "Cannot derive the Qt package baseline from the active Qt build")
    endif()
    set(_lm_qt_packages
        libqt6core6 libqt6gui6 libqt6widgets6 libqt6qml6 libqt6qmlmodels2
        libqt6quick6 libqt6quickcontrols2-6 libqt6quickdialogs2-6
        libqt6quicklayouts6 libqt6quickshapes6 libqt6quicktemplates2-6
        libqt6opengl6 libqt6dbus6 libqt6multimedia6 libqt6network6
        libqt6websockets6 libqt6svg6 libqt6concurrent6
        qml6-module-qtquick qml6-module-qtquick-controls
        qml6-module-qtquick-layouts qml6-module-qtquick-shapes
        qml6-module-qtquick-dialogs qml6-module-qtquick-window
        qml6-module-qtquick-templates qml6-module-qtqml
        qml6-module-qtqml-models2 qml6-module-qtmultimedia)
    set(_lm_qt_deb_dependencies)
    foreach(_package IN LISTS _lm_qt_packages)
        list(APPEND _lm_qt_deb_dependencies "${_package} (>= ${_lm_qt_baseline})")
    endforeach()
    if(LIVEMORPH_ENABLE_DECART_SDK)
        foreach(_lm_livekit_runtime IN ITEMS liblivekit.so liblivekit_ffi.so)
            if(NOT EXISTS "${DECART_LIVEKIT_LOCAL_DIR}/lib/${_lm_livekit_runtime}")
                message(FATAL_ERROR "CPack requires the pinned LiveKit runtime: ${_lm_livekit_runtime}")
            endif()
        endforeach()
        livemorph_append_openssl_deb_dependency("${DECART_LIVEKIT_LOCAL_DIR}/lib/liblivekit.so")
        livemorph_append_openssl_deb_dependency("${DECART_LIVEKIT_LOCAL_DIR}/lib/liblivekit_ffi.so")
        install(FILES
            "${DECART_LIVEKIT_LOCAL_DIR}/lib/liblivekit.so"
            "${DECART_LIVEKIT_LOCAL_DIR}/lib/liblivekit_ffi.so"
            DESTINATION "${CMAKE_INSTALL_LIBDIR}/livemorph")
        set_target_properties(LiveMorph PROPERTIES
            INSTALL_RPATH "$ORIGIN/../${CMAKE_INSTALL_LIBDIR}/livemorph"
            INSTALL_RPATH_USE_LINK_PATH FALSE)
    endif()
    set(_lm_deb_dependencies
        libc6 libstdc++6 libcurl4
        ${_lm_openssl_deb_dependencies}
        ${_lm_qt_deb_dependencies}
        libgstreamer1.0-0 libgstapp-1.0-0 libgstbase-1.0-0 libgstsdp-1.0-0
        libgstvideo-1.0-0 libgstwebrtc-1.0-0 libglib2.0-0
        gstreamer1.0-plugins-base gstreamer1.0-plugins-bad
        gstreamer1.0-plugins-good gstreamer1.0-libav libnice10)
    list(JOIN _lm_deb_dependencies ", " CPACK_DEBIAN_PACKAGE_DEPENDS)
    include(CPack)

    if(BUILD_TESTING)
        set(_lm_package_livekit_arg)
        if(LIVEMORPH_ENABLE_DECART_SDK)
            set(_lm_package_livekit_arg --expect-livekit)
        endif()
        add_test(NAME lm_native_package
            COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/verify_deb_package.py"
                --build-dir "${CMAKE_BINARY_DIR}" --source-dir "${CMAKE_CURRENT_SOURCE_DIR}"
                --configuration "$<CONFIG>" --qt-version "${_lm_qt_baseline}"
                ${_lm_package_livekit_arg})
        set_tests_properties(lm_native_package PROPERTIES TIMEOUT 150)
    endif()
endif()

# Helper target: deploy Qt runtime beside the binary
find_program(WINDEPLOYQT_EXECUTABLE windeployqt HINTS "${Qt6_DIR}/../../../bin")
find_program(MACDEPLOYQT_EXECUTABLE macdeployqt HINTS "${Qt6_DIR}/../../../bin")
if(WINDEPLOYQT_EXECUTABLE)
    add_custom_target(deploy-win
        COMMAND "${WINDEPLOYQT_EXECUTABLE}" --release --qmldir "${CMAKE_CURRENT_SOURCE_DIR}/qml"
                "$<TARGET_FILE:LiveMorph>"
        DEPENDS LiveMorph
        COMMENT "windeployqt: bundle Qt DLLs"
    )
endif()
if(MACDEPLOYQT_EXECUTABLE)
    add_custom_target(deploy-mac
        COMMAND "${MACDEPLOYQT_EXECUTABLE}" "$<TARGET_BUNDLE_DIR:LiveMorph>"
                -qmldir="${CMAKE_CURRENT_SOURCE_DIR}/qml" -always-overwrite
        DEPENDS LiveMorph
        COMMENT "macdeployqt: bundle Qt into .app"
    )
endif()
