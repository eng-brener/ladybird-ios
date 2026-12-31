set(VCPKG_CMAKE_SYSTEM_NAME iOS)
set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_OSX_ARCHITECTURES arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_BUILD_TYPE release)
# Same generation as upstream's macOS 14.4 target (os_sync_wait_on_address needs iOS 17.4).
set(VCPKG_OSX_DEPLOYMENT_TARGET 17.4)
