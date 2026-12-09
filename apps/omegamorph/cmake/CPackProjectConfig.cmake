# CPack loads this file in its own process before invoking each generator.
# TGZ otherwise records staging mtimes and the gzip creation time, producing a
# different archive for identical input bytes. Preserve an explicit caller epoch.
if(CPACK_GENERATOR MATCHES "(^|;)TGZ(;|$)")
    if(NOT DEFINED ENV{SOURCE_DATE_EPOCH})
        set(ENV{SOURCE_DATE_EPOCH} "0")
    endif()
    if(NOT "$ENV{SOURCE_DATE_EPOCH}" MATCHES "^[0-9]+$")
        message(FATAL_ERROR
            "SOURCE_DATE_EPOCH must be a non-negative integer for reproducible TGZ packages")
    endif()
endif()
