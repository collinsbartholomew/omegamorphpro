cmake_minimum_required(VERSION 3.25)

# Call from the iOS target branch only. This deliberately performs no xcrun or
# actool lookup: Xcode compiles the catalog as part of the target build, while
# packaging/ios/package.sh can still compile it for an already-built app.
function(omegamorph_target_ios_assets target source_dir)
    if(NOT TARGET "${target}")
        message(FATAL_ERROR "iOS asset target does not exist: ${target}")
    endif()
    if(NOT IS_ABSOLUTE "${source_dir}")
        message(FATAL_ERROR "iOS asset source root must be absolute: ${source_dir}")
    endif()

    set(asset_catalog "${source_dir}/packaging/ios/Assets.xcassets")
    if(NOT IS_DIRECTORY "${asset_catalog}")
        message(FATAL_ERROR "iOS asset catalog is missing: ${asset_catalog}")
    endif()
    file(REAL_PATH "${source_dir}" source_root_real)
    file(REAL_PATH "${asset_catalog}" asset_catalog_real)
    cmake_path(IS_PREFIX source_root_real "${asset_catalog_real}" NORMALIZE asset_catalog_contained)
    if(NOT asset_catalog_contained)
        message(FATAL_ERROR
            "iOS asset catalog resolves outside the application source tree: "
            "${asset_catalog} -> ${asset_catalog_real}")
    endif()

    set(required_asset_files
        "${asset_catalog}/Contents.json"
        "${asset_catalog}/AppIcon.appiconset/Contents.json"
        "${asset_catalog}/AppIcon.appiconset/AppIcon-ios-marketing-1024.png")
    foreach(required_asset_file IN LISTS required_asset_files)
        if(NOT EXISTS "${required_asset_file}")
            message(FATAL_ERROR "Required iOS asset-catalog input is missing: ${required_asset_file}")
        endif()
        file(REAL_PATH "${required_asset_file}" required_asset_real)
        cmake_path(IS_PREFIX asset_catalog_real "${required_asset_real}" NORMALIZE required_asset_contained)
        if(NOT required_asset_contained)
            message(FATAL_ERROR
                "iOS asset input resolves outside the catalog: "
                "${required_asset_file} -> ${required_asset_real}")
        endif()
    endforeach()

    target_sources("${target}" PRIVATE "${asset_catalog}")
    set_source_files_properties("${asset_catalog}" PROPERTIES
        MACOSX_PACKAGE_LOCATION Resources)
    set_target_properties("${target}" PROPERTIES
        XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME AppIcon)
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
        "${asset_catalog}/Contents.json"
        "${asset_catalog}/AppIcon.appiconset/Contents.json")
    set(OMEGAMORPH_IOS_ASSET_CATALOG "${asset_catalog}" PARENT_SCOPE)
endfunction()
