/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#import "Engine.h"
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Shows the frames of the tab on display, and turns touches and keys into input for it.
@interface PageView : UIView <UITextInputTraits, UIKeyInput, UIGestureRecognizerDelegate>

@property (nonatomic) TabID tab;

- (void)showSurface:(nullable id)surface pixelSize:(CGSize)size done:(nullable dispatch_block_t)done;
- (void)showKeyboard:(EngineKeyboard)keyboard secure:(BOOL)secure;

@end

NS_ASSUME_NONNULL_END
