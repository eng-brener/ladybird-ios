/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibIPC/MachBootstrapListener.h>
#include <LibWebView/FidoHIDDevice.h>
#include <LibWebView/QuarantineMacOS.h>

namespace WebView {

// iOS gives apps no access to HID devices, so there are no USB security keys to find.
Vector<NonnullOwnPtr<FidoHIDDevice>> FidoHIDDevice::open_new_devices(HashTable<u64> const&)
{
    return {};
}

bool FidoHIDDevice::is_any_connected()
{
    return false;
}

// Files of an iOS app have no quarantine attribute.
bool mark_as_web_download(ByteString const&)
{
    return true;
}

}

// Helpers get the ports of their connection directly on iOS, so there is no listener, only a pointer to one that is null.
namespace IPC {

MachBootstrapListener::~MachBootstrapListener() = default;

}
