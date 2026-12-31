/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "TabsViewController.h"
#import "Text.h"

@implementation TabInfo
@end

@implementation TabsViewController {
    NSMutableArray<TabInfo*>* _tabs;
    TabID _shownTab;
    __weak id<TabsViewControllerDelegate> _delegate;
}

- (instancetype)initWithTabs:(NSArray<TabInfo*>*)tabs shownTab:(TabID)tab delegate:(id<TabsViewControllerDelegate>)delegate
{
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped]))
        return nil;
    _tabs = [tabs mutableCopy];
    _shownTab = tab;
    _delegate = delegate;
    self.title = L(@"Tabs", @"Abas");
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(didTapNewTab)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    return self;
}

- (void)close
{
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)didTapNewTab
{
    [_delegate tabsViewControllerDidRequestNewTab:self];
    [self close];
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section
{
    return _tabs.count;
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)path
{
    auto* cell = [tableView dequeueReusableCellWithIdentifier:@"tab"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"tab"];
    auto* tab = _tabs[path.row];
    cell.textLabel.text = tab.state.title.length ? tab.state.title : L(@"New Tab", @"Nova aba");
    cell.detailTextLabel.text = tab.state.url;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.accessoryType = tab.identifier == _shownTab ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView*)tableView didSelectRowAtIndexPath:(NSIndexPath*)path
{
    [_delegate tabsViewController:self didSelectTab:_tabs[path.row].identifier];
    [self close];
}

- (NSString*)tableView:(UITableView*)tableView titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath*)path
{
    return L(@"Close", @"Fechar");
}

- (void)tableView:(UITableView*)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath*)path
{
    if (style != UITableViewCellEditingStyleDelete)
        return;
    auto* tab = _tabs[path.row];
    [_tabs removeObjectAtIndex:path.row];
    [tableView deleteRowsAtIndexPaths:@[ path ] withRowAnimation:UITableViewRowAnimationAutomatic];
    [_delegate tabsViewController:self didCloseTab:tab.identifier];
}

@end
