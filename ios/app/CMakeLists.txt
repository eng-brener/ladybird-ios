# The app: a native UI around LibWebView, with the helpers as libraries in its Frameworks directory.

include("${LADYBIRD_SOURCE_DIR}/UI/cmake/ResourceFiles.cmake")

set(LADYBIRD_IOS_BUNDLE_IDENTIFIER "org.ladybird.ios" CACHE STRING "Bundle identifier of the app")
set(LADYBIRD_IOS_VERSION "0.1.0" CACHE STRING "Version of the app")
set(LADYBIRD_IOS_BUILD "1" CACHE STRING "Build number of the app")
if (CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
    set(LADYBIRD_IOS_PLATFORM iPhoneSimulator)
else()
    set(LADYBIRD_IOS_PLATFORM iPhoneOS)
endif()

set(app_dir "${CMAKE_BINARY_DIR}/Ladybird.app")
configure_file(Info.plist.in "${app_dir}/Info.plist" @ONLY)

add_executable(LadybirdApp
    BrowserViewController.mm
    Engine.mm
    ../port/CoreText.c
    InProcessHost.cpp
    PageView.mm
    TabsViewController.mm
    main.mm
)
set_target_properties(LadybirdApp PROPERTIES OUTPUT_NAME Ladybird MACOSX_BUNDLE OFF RUNTIME_OUTPUT_DIRECTORY "${app_dir}")
set_source_files_properties(BrowserViewController.mm Engine.mm PageView.mm TabsViewController.mm main.mm
    PROPERTIES COMPILE_OPTIONS "-fobjc-arc;-Wno-unused-parameter;-Wno-shadow")
target_link_libraries(LadybirdApp PRIVATE LibCore LibGfx LibIPC LibMain LibURL LibWebCommon LibWebView
    "-framework AVFoundation" "-framework CoreGraphics" "-framework Foundation" "-framework IOSurface" "-framework QuartzCore"
    "-framework UIKit" "-framework UniformTypeIdentifiers")

# The helpers that the engine starts. The others are for what iOS does not let an app do, and starting them just fails.
set(helpers WebContent RequestServer Compositor ImageDecoder AudioServer MediaServer VideoDecoderServer)
set(helper_files "")
foreach (helper IN LISTS helpers)
    list(APPEND helper_files "$<TARGET_FILE:${helper}>")
endforeach()
add_custom_command(OUTPUT "${CMAKE_BINARY_DIR}/helpers.stamp"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${app_dir}/Frameworks"
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different ${helper_files} "${app_dir}/Frameworks"
    COMMAND "${CMAKE_COMMAND}" -E touch "${CMAKE_BINARY_DIR}/helpers.stamp"
    DEPENDS ${helpers} ${helper_files}
    VERBATIM
)
add_custom_target(copy_helpers DEPENDS "${CMAKE_BINARY_DIR}/helpers.stamp")
add_dependencies(LadybirdApp copy_helpers)

foreach (icon IN ITEMS "AppIcon60x60@2x:120" "AppIcon60x60@3x:180" "AppIcon76x76@2x~ipad:152")
    string(REPLACE ":" ";" icon "${icon}")
    list(GET icon 0 icon_name)
    list(GET icon 1 icon_size)
    add_custom_command(TARGET LadybirdApp POST_BUILD
        COMMAND sips -z ${icon_size} ${icon_size} "${CMAKE_CURRENT_SOURCE_DIR}/AppIcon.png" --out "${app_dir}/${icon_name}.png" > /dev/null
    )
endforeach()

# NB: A bundle with a directory named Resources would be taken for one of macOS.
copy_resources_to_build("${app_dir}/BrowserData" LadybirdApp)
