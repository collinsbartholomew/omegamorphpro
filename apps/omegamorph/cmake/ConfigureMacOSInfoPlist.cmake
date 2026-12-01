cmake_minimum_required(VERSION 3.25)

# Generate the template consumed by MACOSX_BUNDLE_INFO_PLIST. CMake's own
# MACOSX_BUNDLE_* placeholders must survive for bundle generation; only the
# OmegaMorph product fields are expanded here.
function(omegamorph_configure_macos_info_plist source_dir binary_dir output_variable)
    set(template_file "${source_dir}/packaging/macos/Info.plist")
    if(NOT EXISTS "${template_file}")
        message(FATAL_ERROR "Missing macOS bundle property-list template: ${template_file}")
    endif()
    string(LENGTH "${OMEGAMORPH_PRODUCT_ID}" OMEGAMORPH_PRODUCT_ID_LENGTH)
    if(NOT OMEGAMORPH_PRODUCT_ID MATCHES "^[A-Za-z][A-Za-z0-9_-]*$"
        OR OMEGAMORPH_PRODUCT_ID_LENGTH LESS 1
        OR OMEGAMORPH_PRODUCT_ID_LENGTH GREATER 64)
        message(FATAL_ERROR
            "OMEGAMORPH_PRODUCT_ID must be a 1-64 character identifier beginning "
            "with a letter and containing only letters, digits, underscores, or dashes")
    endif()
    string(TOLOWER "${OMEGAMORPH_PRODUCT_ID}" OMEGAMORPH_PRODUCT_ID_NORMALIZED)
    if(OMEGAMORPH_PRODUCT_ID_NORMALIZED MATCHES "^(livemorph|lm|morph|live-morph)$")
        message(FATAL_ERROR "OMEGAMORPH_PRODUCT_ID must identify the secondary product slot")
    endif()
    # Match the shared package policy: a valid identifier need not be a valid
    # URI scheme. Underscores and 64-character IDs intentionally produce only
    # the native omegamorph handler rather than failing the whole configure.
    set(OMEGAMORPH_PRODUCT_URI_SCHEME "")
    if(OMEGAMORPH_PRODUCT_ID_NORMALIZED MATCHES "^[a-z][a-z0-9+.-]*$"
        AND OMEGAMORPH_PRODUCT_ID_LENGTH LESS 64)
        set(OMEGAMORPH_PRODUCT_URI_SCHEME "${OMEGAMORPH_PRODUCT_ID_NORMALIZED}")
    endif()

    file(READ "${template_file}" plist_contents)
    set(product_scheme_placeholder
        "                <string>\${OMEGAMORPH_PRODUCT_ID}</string>")
    string(FIND "${plist_contents}" "${product_scheme_placeholder}" scheme_placeholder_position)
    if(scheme_placeholder_position EQUAL -1)
        message(FATAL_ERROR
            "macOS Info.plist must contain an indented product URL-scheme placeholder "
            "${product_scheme_placeholder}")
    endif()

    if("${OMEGAMORPH_PRODUCT_URI_SCHEME}" STREQUAL ""
        OR OMEGAMORPH_PRODUCT_URI_SCHEME STREQUAL "omegamorph")
        # Omit an unusable product scheme and never duplicate the native entry.
        set(product_scheme_entry "")
    else()
        set(product_scheme_entry
            "                <string>${OMEGAMORPH_PRODUCT_URI_SCHEME}</string>")
    endif()
    string(REPLACE "${product_scheme_placeholder}" "${product_scheme_entry}"
        plist_contents "${plist_contents}")

    # Preserve the exact configured identifier in the metadata key. The separate
    # URL-scheme occurrence above is lowercase and may intentionally be omitted.
    string(REPLACE "\${OMEGAMORPH_PRODUCT_ID}" "${OMEGAMORPH_PRODUCT_ID}"
        plist_contents "${plist_contents}")
    if(plist_contents MATCHES "\\$\\{OMEGAMORPH_PRODUCT_ID\\}")
        message(FATAL_ERROR "Unexpanded product placeholder remains in generated macOS Info.plist")
    endif()

    set(output_file "${binary_dir}/omegamorph-macos-Info.plist")
    file(WRITE "${output_file}" "${plist_contents}")
    set(${output_variable} "${output_file}" PARENT_SCOPE)
endfunction()
