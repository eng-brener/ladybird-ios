# iOS apps cannot start processes, so every helper that upstream runs as an executable is built as a dynamic library here,
# which the app loads and whose main() it runs on a thread (see ios/app/InProcess.h). Everything a helper links is static
# and only the function that runs main() is exported, so each one has globals of its own, as a process would.

set(LADYBIRD_IOS_EXPORTS "${CMAKE_CURRENT_LIST_DIR}/helper-exports.txt")

function(ladybird_add_executable name)
    if (NOT name IN_LIST ladybird_helper_processes)
        add_executable(${name} EXCLUDE_FROM_ALL ${ARGN})
        return()
    endif()
    # NB: InProcessHelper.c is first, so that it can keep a copy of the globals from before the other initializers ran.
    add_library(${name} SHARED EXCLUDE_FROM_ALL
        "${LADYBIRD_IOS_DIR}/app/InProcessHelper.c" "${LADYBIRD_IOS_DIR}/port/CoreText.c" ${ARGN})
    set_target_properties(${name} PROPERTIES
        PREFIX ""
        INSTALL_NAME_DIR "@rpath"
        BUILD_WITH_INSTALL_NAME_DIR ON
        LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/helpers"
    )
    # Every tab has one of these, so what one leaves behind is taken back. The others run for as long as the app does.
    if (name STREQUAL "WebContent")
        target_compile_definitions(${name} PRIVATE LADYBIRD_REUSE_HELPER)
    endif()
    target_link_options(${name} PRIVATE "LINKER:-exported_symbols_list,${LADYBIRD_IOS_EXPORTS}")
endfunction()

# An unsigned IPA is signed by whoever installs it.
function(ladybird_sign_helper_process)
endfunction()
