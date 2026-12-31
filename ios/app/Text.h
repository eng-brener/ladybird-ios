/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#import <Foundation/Foundation.h>

// The text in the language of the user, of the two that the app has.
static inline NSString* L(NSString* english, NSString* portuguese)
{
    return [NSLocale.preferredLanguages.firstObject hasPrefix:@"pt"] ? portuguese : english;
}
