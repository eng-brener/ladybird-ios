/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AudioServer/PlatformAudio.h>

namespace Audio {

// iOS has no list of devices. The system routes what an app plays, so there is one output, which stands for that route.
void watch_platform_audio_devices(AudioDeviceListCallback on_device_list)
{
    AudioDeviceEnumeration enumeration;
    enumeration.outputs.append({
        .dom_device_id = "ios:output:default"sv,
        .label = "Default"sv,
        .group_id = {},
        .sample_rate_hz = 48000,
        .channel_count = 2,
        .is_default = true,
    });
    on_device_list(move(enumeration));
}

}
