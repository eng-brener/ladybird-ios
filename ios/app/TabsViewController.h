/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#import "Engine.h"
#import <UIKit/UIKit.h>

@interface TabInfo : NSObject
@property (nonatomic) TabID identifier;
@property (nonatomic) EngineTabState* state;
@property (nonatomic) id surface;
@end

@class TabsViewController;

@protocol TabsViewControllerDelegate <NSObject>
- (void)tabsViewController:(TabsViewController*)controller didSelectTab:(TabID)tab;
- (void)tabsViewController:(TabsViewController*)controller didCloseTab:(TabID)tab;
- (void)tabsViewControllerDidRequestNewTab:(TabsViewController*)controller;
@end

@interface TabsViewController : UITableViewController
- (instancetype)initWithTabs:(NSArray<TabInfo*>*)tabs shownTab:(TabID)tab delegate:(id<TabsViewControllerDelegate>)delegate;
@end
