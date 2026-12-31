/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "PageView.h"
#import <IOSurface/IOSurfaceRef.h>

@implementation PageView {
    CALayer* _frameLayer;
    UIPanGestureRecognizer* _pan;
    CADisplayLink* _momentum;
    CGPoint _momentumVelocity;
    CGPoint _momentumPoint;
    CFTimeInterval _momentumTime;
    CGPoint _scrollRemainder;
    BOOL _pinchStarted;
    CGFloat _lastPinchScale;
    BOOL _wantsKeyboard;
    CGPoint _touchStart;
    CFTimeInterval _lastTapTime;
}

@synthesize keyboardType = _keyboardType;
@synthesize secureTextEntry = _secureTextEntry;
@synthesize autocapitalizationType = _autocapitalizationType;
@synthesize autocorrectionType = _autocorrectionType;
@synthesize spellCheckingType = _spellCheckingType;
@synthesize smartQuotesType = _smartQuotesType;
@synthesize smartDashesType = _smartDashesType;
@synthesize returnKeyType = _returnKeyType;

- (instancetype)initWithFrame:(CGRect)frame
{
    if (!(self = [super initWithFrame:frame]))
        return nil;

    self.backgroundColor = UIColor.systemBackgroundColor;
    self.clipsToBounds = YES;
    self.multipleTouchEnabled = YES;
    _autocapitalizationType = UITextAutocapitalizationTypeNone;
    _autocorrectionType = UITextAutocorrectionTypeNo;
    _spellCheckingType = UITextSpellCheckingTypeNo;
    _smartQuotesType = UITextSmartQuotesTypeNo;
    _smartDashesType = UITextSmartDashesTypeNo;

    _frameLayer = [CALayer layer];
    _frameLayer.anchorPoint = CGPointZero;
    _frameLayer.contentsGravity = kCAGravityResize;
    _frameLayer.actions = @{ @"contents" : NSNull.null, @"bounds" : NSNull.null, @"position" : NSNull.null, @"contentsRect" : NSNull.null };
    [self.layer addSublayer:_frameLayer];

    auto* tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(didTap:)];
    tap.delegate = self;
    [self addGestureRecognizer:tap];

    auto* longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(didLongPress:)];
    [self addGestureRecognizer:longPress];

    _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(didPan:)];
    _pan.maximumNumberOfTouches = 1;
    _pan.allowedScrollTypesMask = UIScrollTypeMaskAll;
    _pan.delegate = self;
    [self addGestureRecognizer:_pan];

    auto* pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(didPinch:)];
    pinch.delegate = self;
    [self addGestureRecognizer:pinch];
    return self;
}

- (void)setTab:(TabID)tab
{
    if (_tab == tab)
        return;
    [self stopMomentum];
    _tab = tab;
}

- (CGFloat)pixelScale
{
    return self.window.screen.scale ?: self.traitCollection.displayScale;
}

- (CGPoint)pixels:(CGPoint)point
{
    auto scale = [self pixelScale];
    return CGPointMake(point.x * scale, point.y * scale);
}

- (void)showSurface:(id)surface pixelSize:(CGSize)size done:(dispatch_block_t)done
{
    auto scale = [self pixelScale];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (done)
        [CATransaction setCompletionBlock:done];
    // NB: The frame keeps the size it was drawn for, so a frame from before a resize is not stretched.
    _frameLayer.frame = CGRectMake(0, 0, size.width / scale, size.height / scale);
    // The surface is often larger than the frame, which is in its corner then.
    auto surfaceRef = (__bridge IOSurfaceRef)surface;
    _frameLayer.contentsRect = surface ? CGRectMake(0, 0, MIN(1.0, size.width / IOSurfaceGetWidth(surfaceRef)), MIN(1.0, size.height / IOSurfaceGetHeight(surfaceRef))) : CGRectMake(0, 0, 1, 1);
    _frameLayer.contents = surface;
    [CATransaction commit];
}

// MARK: - Touches

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
    [self stopMomentum];
    [super touchesBegan:touches withEvent:event];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)first shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)second
{
    return ([first isKindOfClass:UIPinchGestureRecognizer.class] && second == _pan) || ([second isKindOfClass:UIPinchGestureRecognizer.class] && first == _pan);
}

- (void)didTap:(UITapGestureRecognizer*)recognizer
{
    _lastTapTime = CACurrentMediaTime();
    [Engine tapTab:_tab at:[self pixels:[recognizer locationInView:self]] count:1];
    // The page keeps its focus when the user hides the keyboard, so a tap on the same field brings the keyboard back.
    if (_wantsKeyboard && !self.isFirstResponder)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (self->_wantsKeyboard)
                [self becomeFirstResponder];
        });
}

- (void)didLongPress:(UILongPressGestureRecognizer*)recognizer
{
    if (recognizer.state == UIGestureRecognizerStateBegan)
        [Engine longPressTab:_tab at:[self pixels:[recognizer locationInView:self]]];
}

- (void)didPan:(UIPanGestureRecognizer*)recognizer
{
    auto point = [recognizer locationInView:self];
    switch (recognizer.state) {
    case UIGestureRecognizerStateBegan:
        [self stopMomentum];
        _scrollRemainder = CGPointZero;
        // NB: The page scrolls what is under the point where the gesture began for as long as it goes on.
        _touchStart = point;
        [[fallthrough]];
    case UIGestureRecognizerStateChanged: {
        auto translation = [recognizer translationInView:self];
        [recognizer setTranslation:CGPointZero inView:self];
        [self scrollBy:CGPointMake(-translation.x, -translation.y) phase:EngineScrollOngoing];
        break;
    }
    case UIGestureRecognizerStateEnded: {
        auto velocity = [recognizer velocityInView:self];
        if (hypot(velocity.x, velocity.y) < 100) {
            [self scrollBy:CGPointZero phase:EngineScrollEnded];
            break;
        }
        _momentumVelocity = CGPointMake(-velocity.x, -velocity.y);
        _momentumTime = CACurrentMediaTime();
        _momentum = [CADisplayLink displayLinkWithTarget:self selector:@selector(continueMomentum:)];
        [_momentum addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        break;
    }
    case UIGestureRecognizerStateCancelled:
    case UIGestureRecognizerStateFailed:
        [self scrollBy:CGPointZero phase:EngineScrollEnded];
        break;
    default:
        break;
    }
}

- (void)scrollBy:(CGPoint)points phase:(EngineScrollPhase)phase
{
    // The page scrolls by whole pixels, so what is left of one goes to the next event.
    auto delta = [self pixels:points];
    delta.x += _scrollRemainder.x;
    delta.y += _scrollRemainder.y;
    auto whole = CGPointMake(trunc(delta.x), trunc(delta.y));
    _scrollRemainder = CGPointMake(delta.x - whole.x, delta.y - whole.y);
    if (phase != EngineScrollEnded && CGPointEqualToPoint(whole, CGPointZero))
        return;
    [Engine scrollTab:_tab at:[self pixels:_touchStart] delta:whole phase:phase];
}

- (void)continueMomentum:(CADisplayLink*)link
{
    // The rate at which UIScrollView slows down, per millisecond.
    constexpr double deceleration = 0.998;
    auto now = link.targetTimestamp;
    auto elapsed = MAX(0.0, now - _momentumTime);
    _momentumTime = now;
    auto factor = pow(deceleration, elapsed * 1000);
    // The distance is the integral of the velocity over the time that passed.
    auto distance = (factor - 1) / (1000 * log(deceleration));
    auto delta = CGPointMake(_momentumVelocity.x * distance, _momentumVelocity.y * distance);
    _momentumVelocity = CGPointMake(_momentumVelocity.x * factor, _momentumVelocity.y * factor);
    if (hypot(_momentumVelocity.x, _momentumVelocity.y) < 15) {
        [self stopMomentum];
        return;
    }
    [self scrollBy:delta phase:EngineScrollMomentum];
}

- (void)stopMomentum
{
    if (!_momentum)
        return;
    [_momentum invalidate];
    _momentum = nil;
    [self scrollBy:CGPointZero phase:EngineScrollEnded];
}

- (void)didPinch:(UIPinchGestureRecognizer*)recognizer
{
    auto point = [self pixels:[recognizer locationInView:self]];
    switch (recognizer.state) {
    case UIGestureRecognizerStateBegan:
        _lastPinchScale = 1;
        _pinchStarted = NO;
        break;
    case UIGestureRecognizerStateChanged: {
        auto delta = recognizer.scale / _lastPinchScale - 1;
        _lastPinchScale = recognizer.scale;
        [Engine pinchTab:_tab at:point scaleDelta:delta continues:_pinchStarted];
        _pinchStarted = YES;
        break;
    }
    default:
        break;
    }
}

// MARK: - Keyboard

- (BOOL)canBecomeFirstResponder
{
    return YES;
}

- (void)showKeyboard:(EngineKeyboard)keyboard secure:(BOOL)secure
{
    _wantsKeyboard = keyboard != EngineKeyboardNone;
    if (!_wantsKeyboard) {
        [self resignFirstResponder];
        return;
    }

    auto type = UIKeyboardTypeDefault;
    auto returnKey = UIReturnKeyDefault;
    switch (keyboard) {
    case EngineKeyboardURL:
        type = UIKeyboardTypeURL;
        break;
    case EngineKeyboardEmail:
        type = UIKeyboardTypeEmailAddress;
        break;
    case EngineKeyboardNumeric:
        type = UIKeyboardTypeNumberPad;
        break;
    case EngineKeyboardDecimal:
        type = UIKeyboardTypeDecimalPad;
        break;
    case EngineKeyboardTelephone:
        type = UIKeyboardTypePhonePad;
        break;
    case EngineKeyboardSearch:
        returnKey = UIReturnKeySearch;
        break;
    default:
        break;
    }
    if (type != _keyboardType || secure != _secureTextEntry || returnKey != _returnKeyType) {
        _keyboardType = type;
        _returnKeyType = returnKey;
        _secureTextEntry = secure;
        [self reloadInputViews];
    }
    // A page that focuses a field by itself, as many do when they load, does not bring up the keyboard.
    if (!self.isFirstResponder && CACurrentMediaTime() - _lastTapTime < 1.5)
        [self becomeFirstResponder];
}

- (BOOL)hasText
{
    return YES;
}

- (void)insertText:(NSString*)text
{
    if ([text isEqualToString:@"\n"])
        [Engine pressKey:EngineKeyReturn shift:NO inTab:_tab];
    else if ([text isEqualToString:@"\t"])
        [Engine pressKey:EngineKeyTab shift:NO inTab:_tab];
    else
        [Engine insertText:text inTab:_tab];
}

- (void)deleteBackward
{
    [Engine pressKey:EngineKeyBackspace shift:NO inTab:_tab];
}

- (void)paste:(id)sender
{
    if (auto* text = UIPasteboard.generalPasteboard.string)
        [Engine insertText:text inTab:_tab];
}

// The keys of a hardware keyboard that type nothing.
- (NSArray<UIKeyCommand*>*)keyCommands
{
    auto* commands = [NSMutableArray<UIKeyCommand*> new];
    for (NSString* input in @[ UIKeyInputLeftArrow, UIKeyInputRightArrow, UIKeyInputUpArrow, UIKeyInputDownArrow, UIKeyInputEscape, @"\t" ]) {
        for (NSNumber* modifiers in @[ @0, @(UIKeyModifierShift) ]) {
            auto* command = [UIKeyCommand keyCommandWithInput:input modifierFlags:(UIKeyModifierFlags)modifiers.integerValue action:@selector(didPressKey:)];
            command.wantsPriorityOverSystemBehavior = YES;
            [commands addObject:command];
        }
    }
    return commands;
}

- (void)didPressKey:(UIKeyCommand*)command
{
    NSDictionary<NSString*, NSNumber*>* keys = @{
        UIKeyInputLeftArrow : @(EngineKeyLeft),
        UIKeyInputRightArrow : @(EngineKeyRight),
        UIKeyInputUpArrow : @(EngineKeyUp),
        UIKeyInputDownArrow : @(EngineKeyDown),
        UIKeyInputEscape : @(EngineKeyEscape),
        @"\t" : @(EngineKeyTab),
    };
    [Engine pressKey:(EngineKey)keys[command.input].integerValue shift:(command.modifierFlags & UIKeyModifierShift) != 0 inTab:_tab];
}

@end
