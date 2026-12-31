/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibDevTools/LaunchApplicationMacOS.h>

namespace DevTools {

ErrorOr<pid_t> launch_macos_application(StringView, Vector<ByteString> const&)
{
    return Error::from_string_literal("iOS apps cannot launch other applications");
}

}
