/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BrowserViewController.h"
#import "PageView.h"
#import "TabsViewController.h"
#import "Text.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface BrowserViewController () <UITextFieldDelegate, UIDocumentPickerDelegate, TabsViewControllerDelegate>
@end

@implementation BrowserViewController {
    PageView* _page;
    UIView* _bar;
    UITextField* _address;
    UIButton* _reload;
    UIProgressView* _progress;
    UIBarButtonItem* _back;
    UIBarButtonItem* _forward;
    UIBarButtonItem* _share;
    UIBarButtonItem* _tabsButton;
    UIBarButtonItem* _menu;
    UIToolbar* _toolbar;
    UILabel* _status;
    NSLayoutConstraint* _barBottom;
    NSLayoutConstraint* _toolbarBottom;

    UIView* _findBar;
    UITextField* _findField;

    NSMutableArray<TabInfo*>* _tabs;
    TabID _shownTab;
    BOOL _engineStarted;
    BOOL _engineStartRequested;
    NSString* _pendingAddress;
    CGFloat _keyboardOverlap;
    BOOL _typingInBar;

    void (^_filesCompletion)(NSArray<NSURL*>*);
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _tabs = [NSMutableArray new];

    _page = [PageView new];
    _page.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_page];

    _status = [UILabel new];
    _status.translatesAutoresizingMaskIntoConstraints = NO;
    _status.numberOfLines = 0;
    _status.textAlignment = NSTextAlignmentCenter;
    _status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _status.textColor = UIColor.secondaryLabelColor;
    _status.text = L(@"Starting…", @"Iniciando…");
    [self.view addSubview:_status];

    _bar = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    _bar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_bar];
    auto* content = ((UIVisualEffectView*)_bar).contentView;

    _address = [UITextField new];
    _address.translatesAutoresizingMaskIntoConstraints = NO;
    _address.delegate = self;
    _address.placeholder = L(@"Search or enter address", @"Busque ou digite um endereço");
    _address.keyboardType = UIKeyboardTypeWebSearch;
    _address.returnKeyType = UIReturnKeyGo;
    _address.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _address.autocorrectionType = UITextAutocorrectionTypeNo;
    _address.spellCheckingType = UITextSpellCheckingTypeNo;
    _address.clearButtonMode = UITextFieldViewModeWhileEditing;
    _address.textAlignment = NSTextAlignmentCenter;
    _address.backgroundColor = UIColor.tertiarySystemFillColor;
    _address.layer.cornerRadius = 12;
    _address.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    _address.leftViewMode = UITextFieldViewModeAlways;
    _address.accessibilityIdentifier = @"address";
    [content addSubview:_address];

    _reload = [UIButton buttonWithType:UIButtonTypeSystem];
    [_reload setImage:[UIImage systemImageNamed:@"arrow.clockwise"] forState:UIControlStateNormal];
    _reload.frame = CGRectMake(0, 0, 40, 40);
    [_reload addTarget:self action:@selector(didTapReload) forControlEvents:UIControlEventTouchUpInside];
    _address.rightView = _reload;
    _address.rightViewMode = UITextFieldViewModeUnlessEditing;

    _progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleBar];
    _progress.translatesAutoresizingMaskIntoConstraints = NO;
    _progress.hidden = YES;
    [content addSubview:_progress];

    _toolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    _toolbar.translatesAutoresizingMaskIntoConstraints = NO;
    auto* appearance = [UIToolbarAppearance new];
    [appearance configureWithTransparentBackground];
    _toolbar.standardAppearance = appearance;
    _toolbar.scrollEdgeAppearance = appearance;
    _back = [self itemWithImage:@"chevron.backward" label:L(@"Back", @"Voltar") action:@selector(didTapBack)];
    _forward = [self itemWithImage:@"chevron.forward" label:L(@"Forward", @"Avançar") action:@selector(didTapForward)];
    _share = [self itemWithImage:@"square.and.arrow.up" label:L(@"Share", @"Compartilhar") action:@selector(didTapShare)];
    _tabsButton = [self itemWithImage:@"square.on.square" label:L(@"Tabs", @"Abas") action:@selector(didTapTabs)];
    _menu = [self itemWithImage:@"ellipsis.circle" label:L(@"More", @"Mais") action:nil];
    _menu.menu = [self makeMenu];
    _back.enabled = _forward.enabled = NO;
    auto space = ^{ return [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil]; };
    _toolbar.items = @[ _back, space(), _forward, space(), _share, space(), _tabsButton, space(), _menu ];
    [content addSubview:_toolbar];

    auto* safe = self.view.safeAreaLayoutGuide;
    _toolbarBottom = [_toolbar.bottomAnchor constraintEqualToAnchor:content.bottomAnchor];
    _barBottom = [_bar.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [_page.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_page.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_page.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_page.bottomAnchor constraintEqualToAnchor:_bar.topAnchor],

        [_status.centerYAnchor constraintEqualToAnchor:_page.centerYAnchor],
        [_status.leadingAnchor constraintEqualToAnchor:_page.leadingAnchor constant:24],
        [_status.trailingAnchor constraintEqualToAnchor:_page.trailingAnchor constant:-24],

        [_bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_bar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        _barBottom,

        [_progress.topAnchor constraintEqualToAnchor:content.topAnchor],
        [_progress.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [_progress.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],

        [_address.topAnchor constraintEqualToAnchor:content.topAnchor constant:8],
        [_address.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [_address.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [_address.heightAnchor constraintEqualToConstant:42],
        [_toolbar.heightAnchor constraintEqualToConstant:44],

        [_toolbar.topAnchor constraintEqualToAnchor:_address.bottomAnchor constant:2],
        [_toolbar.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_toolbar.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        _toolbarBottom,
    ]];

    auto* center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [center addObserver:self selector:@selector(didBecomeActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(didEnterBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [self registerForTraitChanges:@[ UITraitUserInterfaceStyle.class ] withAction:@selector(updateColors)];
}

- (UIBarButtonItem*)itemWithImage:(NSString*)image label:(NSString*)label action:(SEL)action
{
    auto* item = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:image] style:UIBarButtonItemStylePlain target:action ? self : nil action:action];
    item.accessibilityLabel = label;
    return item;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    auto scale = self.view.window.screen.scale;
    if (!self.view.window || CGRectIsEmpty(_page.bounds))
        return;
    auto size = CGSizeMake(round(_page.bounds.size.width * scale), round(_page.bounds.size.height * scale));
    if (_engineStartRequested) {
        [Engine resizeViewport:size];
        return;
    }
    _engineStartRequested = YES;
    auto* screen = self.view.window.screen;
    auto screenSize = CGSizeMake(screen.bounds.size.width * scale, screen.bounds.size.height * scale);
    [Engine startWithDelegate:self viewportSize:size scale:scale framesPerSecond:screen.maximumFramesPerSecond screenSize:screenSize languages:NSLocale.preferredLanguages];
}

- (void)updateColors
{
    [Engine setDark:self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark];
}

- (void)didBecomeActive
{
    [Engine setAppActive:YES];
}

- (void)didEnterBackground
{
    [Engine setAppActive:NO];
}

- (void)keyboardWillChange:(NSNotification*)notification
{
    auto frame = [self.view convertRect:[notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromView:nil];
    _keyboardOverlap = MAX(0.0, CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(frame));
    [self placeBar];
    [UIView animateWithDuration:[notification.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue] animations:^{
        [self.view layoutIfNeeded];
    }];
}

- (void)viewSafeAreaInsetsDidChange
{
    [super viewSafeAreaInsetsDidChange];
    [self placeBar];
}

- (void)placeBar
{
    auto safeBottom = self.view.safeAreaInsets.bottom;
    if (_keyboardOverlap <= 0) {
        _toolbarBottom.constant = -safeBottom;
        _barBottom.constant = 0;
        return;
    }
    _toolbarBottom.constant = 0;
    // The bar is on top of the keyboard when typing goes to it. When it goes to the page, the page gets that space.
    auto barHeight = 8.0 + 42 + 2 + 44;
    _barBottom.constant = -_keyboardOverlap + (_typingInBar ? 0 : barHeight);
}

// MARK: - Actions

- (void)openAddress:(NSString*)address
{
    if (!_engineStarted)
        _pendingAddress = address;
    else
        [Engine openTabWithAddress:address activate:YES];
}

- (TabInfo*)infoForTab:(TabID)tab
{
    for (TabInfo* info in _tabs) {
        if (info.identifier == tab)
            return info;
    }
    return nil;
}

- (void)didTapBack { [Engine goBackInTab:_shownTab]; }
- (void)didTapForward { [Engine goForwardInTab:_shownTab]; }

- (void)didTapReload
{
    if ([self infoForTab:_shownTab].state.loading)
        [Engine stopTab:_shownTab];
    else
        [Engine reloadTab:_shownTab];
}

- (void)didTapShare
{
    auto* url = [NSURL URLWithString:[self infoForTab:_shownTab].state.url ?: @""];
    if (!url)
        return;
    auto* sheet = [[UIActivityViewController alloc] initWithActivityItems:@[ url ] applicationActivities:nil];
    sheet.popoverPresentationController.sourceItem = _share;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)didTapTabs
{
    [self.view endEditing:YES];
    auto* tabs = [[TabsViewController alloc] initWithTabs:_tabs shownTab:_shownTab delegate:self];
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:tabs] animated:YES completion:nil];
}

- (UIMenu*)makeMenu
{
    __weak BrowserViewController* weakSelf = self;
    auto action = ^(NSString* title, NSString* image, void (^run)(BrowserViewController*)) {
        return [UIAction actionWithTitle:title image:[UIImage systemImageNamed:image] identifier:nil handler:^(UIAction*) {
            if (BrowserViewController* strongSelf = weakSelf)
                run(strongSelf);
        }];
    };
    auto page = ^(NSString* address) {
        return ^(BrowserViewController* self) { [Engine openTabWithAddress:address activate:YES]; };
    };
    auto* zoom = [UIMenu menuWithTitle:L(@"Zoom", @"Zoom") image:[UIImage systemImageNamed:@"textformat.size"] identifier:nil options:0 children:@[
        action(L(@"Zoom In", @"Aumentar"), @"plus.magnifyingglass", ^(BrowserViewController* self) { [Engine zoomTab:self->_shownTab step:1]; }),
        action(L(@"Zoom Out", @"Diminuir"), @"minus.magnifyingglass", ^(BrowserViewController* self) { [Engine zoomTab:self->_shownTab step:-1]; }),
        action(L(@"Actual Size", @"Tamanho original"), @"1.magnifyingglass", ^(BrowserViewController* self) { [Engine zoomTab:self->_shownTab step:0]; }),
    ]];
    return [UIMenu menuWithChildren:@[
        action(L(@"New Tab", @"Nova aba"), @"plus.square.on.square", page(@"about:newtab")),
        action(L(@"Find in Page", @"Buscar na página"), @"magnifyingglass", ^(BrowserViewController* self) { [self showFindBar]; }),
        zoom,
        action(L(@"History", @"Histórico"), @"clock", page(@"about:history")),
        action(L(@"Downloads", @"Downloads"), @"arrow.down.circle", page(@"about:downloads")),
        action(L(@"Settings", @"Ajustes"), @"gearshape", page(@"about:settings")),
        action(L(@"About Ladybird", @"Sobre o Ladybird"), @"info.circle", page(@"about:version")),
    ]];
}

- (void)showFindBar
{
    if (_findBar) {
        [_findField becomeFirstResponder];
        return;
    }
    _findBar = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    _findBar.translatesAutoresizingMaskIntoConstraints = NO;
    auto* content = ((UIVisualEffectView*)_findBar).contentView;

    _findField = [UITextField new];
    _findField.placeholder = L(@"Find in Page", @"Buscar na página");
    _findField.borderStyle = UITextBorderStyleRoundedRect;
    _findField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _findField.autocorrectionType = UITextAutocorrectionTypeNo;
    _findField.returnKeyType = UIReturnKeySearch;
    _findField.delegate = self;
    [_findField addTarget:self action:@selector(didChangeFindText) forControlEvents:UIControlEventEditingChanged];
    [_findField setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    auto button = ^(NSString* image, SEL selector) {
        auto* button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setImage:[UIImage systemImageNamed:image] forState:UIControlStateNormal];
        [button addTarget:self action:selector forControlEvents:UIControlEventTouchUpInside];
        [button.widthAnchor constraintEqualToConstant:40].active = YES;
        return button;
    };
    auto* stack = [[UIStackView alloc] initWithArrangedSubviews:@[ _findField, button(@"chevron.up", @selector(findPrevious)), button(@"chevron.down", @selector(findNext)), button(@"xmark", @selector(hideFindBar)) ]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];
    [self.view addSubview:_findBar];
    auto* safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_findBar.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_findBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_findBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-6],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-6],
        [stack.heightAnchor constraintEqualToConstant:40],
    ]];
    [_findField becomeFirstResponder];
}

- (void)didChangeFindText
{
    if (_findField.text.length)
        [Engine findInTab:_shownTab text:_findField.text];
    else
        [Engine endFindInTab:_shownTab];
}

- (void)findNext { [Engine findNextInTab:_shownTab forward:YES]; }
- (void)findPrevious { [Engine findNextInTab:_shownTab forward:NO]; }

- (void)hideFindBar
{
    [_findBar removeFromSuperview];
    _findBar = nil;
    _findField = nil;
    [Engine endFindInTab:_shownTab];
}

// MARK: - Address

- (BOOL)textFieldShouldBeginEditing:(UITextField*)field
{
    // NB: The keyboard asks for space before the editing begins.
    _typingInBar = field == _address;
    return YES;
}

- (void)textFieldDidBeginEditing:(UITextField*)field
{
    [self placeBar];
    if (field != _address)
        return;
    field.textAlignment = NSTextAlignmentNatural;
    auto* url = [self infoForTab:_shownTab].state.url;
    field.text = [url isEqualToString:@"about:newtab"] ? @"" : url;
    dispatch_async(dispatch_get_main_queue(), ^{ [field selectAll:nil]; });
}

- (void)textFieldDidEndEditing:(UITextField*)field
{
    _typingInBar = NO;
    if (field != _address)
        return;
    field.textAlignment = NSTextAlignmentCenter;
    [self updateBar];
}

- (BOOL)textFieldShouldReturn:(UITextField*)field
{
    if (field == _findField) {
        [self findNext];
        return NO;
    }
    auto* text = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [field resignFirstResponder];
    if (text.length)
        [Engine load:text inTab:_shownTab];
    return NO;
}

- (void)updateBar
{
    auto* state = [self infoForTab:_shownTab].state;
    _back.enabled = state.canGoBack;
    _forward.enabled = state.canGoForward;
    _share.enabled = [state.url hasPrefix:@"http"];
    [_reload setImage:[UIImage systemImageNamed:state.loading ? @"xmark" : @"arrow.clockwise"] forState:UIControlStateNormal];
    _reload.accessibilityLabel = state.loading ? L(@"Stop", @"Parar") : L(@"Reload", @"Recarregar");
    auto count = _tabs.count;
    _tabsButton.image = [UIImage systemImageNamed:count >= 1 && count <= 50 ? [NSString stringWithFormat:@"%lu.square", (unsigned long)count] : @"square.on.square"];

    if (state.loading && _progress.hidden) {
        _progress.progress = 0.1;
        _progress.hidden = NO;
        [UIView animateWithDuration:6 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{ [self->_progress setProgress:0.85 animated:YES]; } completion:nil];
    } else if (!state.loading) {
        _progress.hidden = YES;
    }

    if (_address.isEditing)
        return;
    auto* url = [NSURLComponents componentsWithString:state.url ?: @""];
    if ([state.url isEqualToString:@"about:newtab"])
        _address.text = @"";
    else if (url.host.length)
        _address.text = [url.host hasPrefix:@"www."] ? [url.host substringFromIndex:4] : url.host;
    else
        _address.text = state.url;
}

- (void)showTab:(TabID)tab
{
    if (_shownTab != tab) {
        [self hideFindBar];
        [_page showKeyboard:EngineKeyboardNone secure:NO];
        [_page showSurface:nil pixelSize:CGSizeZero done:nil];
    }
    _shownTab = tab;
    _page.tab = tab;
    [Engine showTab:tab];
    [self updateBar];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    [Engine didReceiveMemoryWarning];
}

// MARK: - EngineDelegate

- (void)engineDidStart
{
    _engineStarted = YES;
    _status.hidden = YES;
    [self updateColors];
    [Engine openTabWithAddress:_pendingAddress activate:YES];
    _pendingAddress = nil;
}

- (void)engineDidFailWithMessage:(NSString*)message
{
    _status.hidden = NO;
    _status.text = [NSString stringWithFormat:@"%@\n%@", L(@"The browser could not start.", @"O navegador não pôde iniciar."), message];
}

- (void)tabDidOpen:(TabID)tab activate:(BOOL)activate
{
    if (![self infoForTab:tab]) {
        auto* info = [TabInfo new];
        info.identifier = tab;
        [_tabs addObject:info];
    }
    if (activate || !_shownTab)
        [self showTab:tab];
    else
        [self updateBar];
}

- (void)tabDidClose:(TabID)tab
{
    auto* info = [self infoForTab:tab];
    if (!info)
        return;
    auto index = [_tabs indexOfObject:info];
    [_tabs removeObject:info];
    if (tab == _shownTab) {
        _shownTab = 0;
        if (_tabs.count)
            [self showTab:_tabs[MIN(index, _tabs.count - 1)].identifier];
        else
            [Engine openTabWithAddress:nil activate:YES];
    }
    [self updateBar];
}

- (void)tab:(TabID)tab didChangeState:(EngineTabState*)state
{
    auto* info = [self infoForTab:tab];
    info.state = state;
    if (tab == _shownTab)
        [self updateBar];
}

- (void)tab:(TabID)tab didPresentSurface:(id)surface pixelSize:(CGSize)size done:(dispatch_block_t)done
{
    [self infoForTab:tab].surface = surface;
    if (tab == _shownTab)
        [_page showSurface:surface pixelSize:size done:done];
    else
        done();
}

- (void)tab:(TabID)tab didRequestKeyboard:(EngineKeyboard)keyboard secure:(BOOL)secure caretBottom:(CGFloat)caretBottom
{
    if (tab != _shownTab || _address.isEditing || _findField.isEditing)
        return;
    [_page showKeyboard:keyboard secure:secure];
}

- (UIViewController*)presenter
{
    UIViewController* presenter = self;
    while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed)
        presenter = presenter.presentedViewController;
    return presenter;
}

- (void)tab:(TabID)tab didRequestDialog:(EngineDialogKind)kind origin:(NSString*)origin message:(NSString*)message defaultText:(NSString*)text completion:(void (^)(BOOL, NSString*))completion
{
    if (kind == EngineDialogBeforeUnload)
        message = L(@"Changes you made may not be saved. Leave this page?", @"As alterações podem não ser salvas. Sair da página?");
    auto* alert = [UIAlertController alertControllerWithTitle:origin message:message preferredStyle:UIAlertControllerStyleAlert];
    if (kind == EngineDialogPrompt)
        [alert addTextFieldWithConfigurationHandler:^(UITextField* field) { field.text = text; }];
    if (kind != EngineDialogAlert)
        [alert addAction:[UIAlertAction actionWithTitle:L(@"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:^(UIAlertAction*) { completion(NO, nil); }]];
    __weak UIAlertController* weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:kind == EngineDialogBeforeUnload ? L(@"Leave", @"Sair") : @"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction*) { completion(YES, weakAlert.textFields.firstObject.text); }]];
    [[self presenter] presentViewController:alert animated:YES completion:nil];
}

- (void)tab:(TabID)tab didRequestCredentialsForHost:(NSString*)host completion:(void (^)(NSString*, NSString*))completion
{
    auto* alert = [UIAlertController alertControllerWithTitle:host message:L(@"This site asks you to sign in.", @"Este site pede usuário e senha.") preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = L(@"User name", @"Usuário");
        field.textContentType = UITextContentTypeUsername;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.placeholder = L(@"Password", @"Senha");
        field.secureTextEntry = YES;
        field.textContentType = UITextContentTypePassword;
    }];
    __weak UIAlertController* weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:L(@"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:^(UIAlertAction*) { completion(nil, nil); }]];
    [alert addAction:[UIAlertAction actionWithTitle:L(@"Sign In", @"Entrar") style:UIAlertActionStyleDefault handler:^(UIAlertAction*) {
        completion(weakAlert.textFields[0].text ?: @"", weakAlert.textFields[1].text ?: @"");
    }]];
    [[self presenter] presentViewController:alert animated:YES completion:nil];
}

- (void)tab:(TabID)tab didRequestPermission:(NSString*)permission origin:(NSString*)origin completion:(void (^)(BOOL))completion
{
    auto* message = [NSString stringWithFormat:L(@"This site wants to use: %@", @"Este site quer usar: %@"), permission];
    auto* alert = [UIAlertController alertControllerWithTitle:origin message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:L(@"Don't Allow", @"Não permitir") style:UIAlertActionStyleCancel handler:^(UIAlertAction*) { completion(NO); }]];
    [alert addAction:[UIAlertAction actionWithTitle:L(@"Allow", @"Permitir") style:UIAlertActionStyleDefault handler:^(UIAlertAction*) { completion(YES); }]];
    [[self presenter] presentViewController:alert animated:YES completion:nil];
}

- (void)tab:(TabID)tab didRequestSelection:(NSArray<EngineSelectItem*>*)items atRect:(CGRect)rect completion:(void (^)(NSNumber*))completion
{
    auto* sheet = [UIAlertController alertControllerWithTitle:nil message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (EngineSelectItem* item in items) {
        auto* title = item.selected ? [@"✓ " stringByAppendingString:item.label] : item.label;
        auto* action = [UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction*) { completion(@(item.identifier)); }];
        action.enabled = !item.disabled;
        [sheet addAction:action];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:L(@"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:^(UIAlertAction*) { completion(nil); }]];
    auto scale = self.view.window.screen.scale;
    sheet.popoverPresentationController.sourceView = _page;
    sheet.popoverPresentationController.sourceRect = CGRectMake(rect.origin.x / scale, rect.origin.y / scale, rect.size.width / scale, rect.size.height / scale);
    [[self presenter] presentViewController:sheet animated:YES completion:nil];
}

- (void)tab:(TabID)tab didRequestFilesAllowingMultiple:(BOOL)multiple completion:(void (^)(NSArray<NSURL*>*))completion
{
    // NB: The picker copies the files into the app, so the engine opens them without further ado.
    auto* picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeItem ] asCopy:YES];
    picker.allowsMultipleSelection = multiple;
    picker.delegate = self;
    _filesCompletion = completion;
    [[self presenter] presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController*)picker didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls
{
    if (auto completion = _filesCompletion)
        completion(urls);
    _filesCompletion = nil;
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)picker
{
    [self documentPicker:picker didPickDocumentsAtURLs:@[]];
}

- (void)tab:(TabID)tab didRequestMenuAtPoint:(CGPoint)point link:(NSString*)link image:(NSString*)image selectedText:(NSString*)text editable:(BOOL)editable
{
    if (tab != _shownTab)
        return;
    auto* sheet = [UIAlertController alertControllerWithTitle:link ?: image message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    auto add = ^(NSString* title, dispatch_block_t run) {
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction*) { run(); }]];
    };
    if (link) {
        add(L(@"Open in New Tab", @"Abrir em nova aba"), ^{ [Engine openTabWithAddress:link activate:YES]; });
        add(L(@"Open in Background", @"Abrir em segundo plano"), ^{ [Engine openTabWithAddress:link activate:NO]; });
        add(L(@"Copy Link", @"Copiar link"), ^{ UIPasteboard.generalPasteboard.string = link; });
    }
    if (image)
        add(L(@"Open Image in New Tab", @"Abrir imagem em nova aba"), ^{ [Engine openTabWithAddress:image activate:YES]; });
    if (text.length) {
        add(L(@"Copy", @"Copiar"), ^{ [Engine copyInTab:tab]; });
        if (editable)
            add(L(@"Cut", @"Recortar"), ^{ [Engine cutInTab:tab]; });
    }
    if (editable)
        add(L(@"Paste", @"Colar"), ^{ [self->_page paste:nil]; });
    add(L(@"Select All", @"Selecionar tudo"), ^{ [Engine selectAllInTab:tab]; });
    [sheet addAction:[UIAlertAction actionWithTitle:L(@"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
    auto scale = self.view.window.screen.scale;
    sheet.popoverPresentationController.sourceView = _page;
    sheet.popoverPresentationController.sourceRect = CGRectMake(point.x / scale, point.y / scale, 1, 1);
    [[self presenter] presentViewController:sheet animated:YES completion:nil];
}

- (void)tabDidCrash:(TabID)tab
{
    [self updateBar];
}

- (void)didFinishDownload:(NSString*)name path:(NSString*)path
{
    auto* sheet = [[UIActivityViewController alloc] initWithActivityItems:@[ [NSURL fileURLWithPath:path] ] applicationActivities:nil];
    sheet.popoverPresentationController.sourceItem = _share;
    auto* alert = [UIAlertController alertControllerWithTitle:L(@"Download finished", @"Download concluído") message:name preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:L(@"Share…", @"Compartilhar…") style:UIAlertActionStyleDefault handler:^(UIAlertAction*) { [[self presenter] presentViewController:sheet animated:YES completion:nil]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [[self presenter] presentViewController:alert animated:YES completion:nil];
}

- (void)showError:(NSString*)message
{
    auto* alert = [UIAlertController alertControllerWithTitle:nil message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [[self presenter] presentViewController:alert animated:YES completion:nil];
}

- (void)setPasteboardText:(NSString*)text
{
    UIPasteboard.generalPasteboard.string = text;
}

// MARK: - TabsViewControllerDelegate

- (void)tabsViewController:(TabsViewController*)controller didSelectTab:(TabID)tab
{
    [self showTab:tab];
}

- (void)tabsViewController:(TabsViewController*)controller didCloseTab:(TabID)tab
{
    [Engine closeTab:tab];
}

- (void)tabsViewControllerDidRequestNewTab:(TabsViewController*)controller
{
    [Engine openTabWithAddress:nil activate:YES];
}

@end
