/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#import "Engine.h"
#import <UIKit/UIKit.h>

@interface BrowserViewController : UIViewController <EngineDelegate>

- (void)openAddress:(NSString*)address;

@end
