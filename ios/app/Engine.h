/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef uint64_t TabID;

typedef NS_ENUM(NSInteger, EngineDialogKind) {
    EngineDialogAlert,
    EngineDialogConfirm,
    EngineDialogPrompt,
    EngineDialogBeforeUnload,
};

typedef NS_ENUM(NSInteger, EngineKeyboard) {
    EngineKeyboardNone,
    EngineKeyboardText,
    EngineKeyboardURL,
    EngineKeyboardEmail,
    EngineKeyboardNumeric,
    EngineKeyboardDecimal,
    EngineKeyboardTelephone,
    EngineKeyboardSearch,
};

typedef NS_ENUM(NSInteger, EngineScrollPhase) {
    EngineScrollOngoing,
    EngineScrollMomentum,
    EngineScrollEnded,
};

typedef NS_ENUM(NSInteger, EngineKey) {
    EngineKeyReturn,
    EngineKeyBackspace,
    EngineKeyTab,
    EngineKeyEscape,
    EngineKeyLeft,
    EngineKeyRight,
    EngineKeyUp,
    EngineKeyDown,
};

@interface EngineSelectItem : NSObject
@property (nonatomic) uint32_t identifier;
@property (nonatomic, copy) NSString* label;
@property (nonatomic) BOOL selected;
@property (nonatomic) BOOL disabled;
@end

@interface EngineTabState : NSObject
@property (nonatomic, copy) NSString* url;
@property (nonatomic, copy) NSString* title;
@property (nonatomic) BOOL loading;
@property (nonatomic) BOOL canGoBack;
@property (nonatomic) BOOL canGoForward;
@end

// What the engine tells the UI. Everything is called on the main thread.
@protocol EngineDelegate <NSObject>
- (void)engineDidStart;
- (void)engineDidFailWithMessage:(NSString*)message;
- (void)tabDidOpen:(TabID)tab activate:(BOOL)activate;
- (void)tabDidClose:(TabID)tab;
- (void)tab:(TabID)tab didChangeState:(EngineTabState*)state;
// The surface is an IOSurface. The engine draws into the previous one again once the block is called.
- (void)tab:(TabID)tab didPresentSurface:(id)surface pixelSize:(CGSize)size done:(dispatch_block_t)done;
- (void)tab:(TabID)tab didRequestKeyboard:(EngineKeyboard)keyboard secure:(BOOL)secure caretBottom:(CGFloat)caretBottom;
- (void)tab:(TabID)tab didRequestDialog:(EngineDialogKind)kind origin:(NSString*)origin message:(NSString*)message defaultText:(nullable NSString*)text completion:(void (^)(BOOL accepted, NSString* _Nullable text))completion;
- (void)tab:(TabID)tab didRequestCredentialsForHost:(NSString*)host completion:(void (^)(NSString* _Nullable user, NSString* _Nullable password))completion;
- (void)tab:(TabID)tab didRequestPermission:(NSString*)permission origin:(NSString*)origin completion:(void (^)(BOOL allowed))completion;
- (void)tab:(TabID)tab didRequestSelection:(NSArray<EngineSelectItem*>*)items atRect:(CGRect)rect completion:(void (^)(NSNumber* _Nullable identifier))completion;
- (void)tab:(TabID)tab didRequestFilesAllowingMultiple:(BOOL)multiple completion:(void (^)(NSArray<NSURL*>* files))completion;
- (void)tab:(TabID)tab didRequestMenuAtPoint:(CGPoint)point link:(nullable NSString*)link image:(nullable NSString*)image selectedText:(nullable NSString*)text editable:(BOOL)editable;
- (void)tabDidCrash:(TabID)tab;
- (void)didFinishDownload:(NSString*)name path:(NSString*)path;
- (void)showError:(NSString*)message;
- (void)setPasteboardText:(NSString*)text;
@end

// The browser itself, which runs on a thread of its own with an event loop of its own. The UI calls this from the main
// thread. Sizes and positions are in pixels.
@interface Engine : NSObject

+ (void)startWithDelegate:(id<EngineDelegate>)delegate viewportSize:(CGSize)size scale:(CGFloat)scale framesPerSecond:(double)fps screenSize:(CGSize)screenSize languages:(NSArray<NSString*>*)languages;

+ (void)openTabWithAddress:(nullable NSString*)address activate:(BOOL)activate;
+ (void)closeTab:(TabID)tab;
+ (void)showTab:(TabID)tab;
// Lets go of the pages of the tabs that are not shown.
+ (void)didReceiveMemoryWarning;
+ (void)setAppActive:(BOOL)active;
+ (void)setDark:(BOOL)dark;

+ (void)load:(NSString*)address inTab:(TabID)tab;
+ (void)reloadTab:(TabID)tab;
+ (void)stopTab:(TabID)tab;
+ (void)goBackInTab:(TabID)tab;
+ (void)goForwardInTab:(TabID)tab;

+ (void)resizeViewport:(CGSize)size;
+ (void)zoomTab:(TabID)tab step:(NSInteger)step;

+ (void)tapTab:(TabID)tab at:(CGPoint)point count:(NSInteger)count;
+ (void)longPressTab:(TabID)tab at:(CGPoint)point;
+ (void)pressTab:(TabID)tab at:(CGPoint)point phase:(NSInteger)phase;
+ (void)scrollTab:(TabID)tab at:(CGPoint)point delta:(CGPoint)delta phase:(EngineScrollPhase)phase;
+ (void)pinchTab:(TabID)tab at:(CGPoint)point scaleDelta:(double)delta continues:(BOOL)continues;

+ (void)insertText:(NSString*)text inTab:(TabID)tab;
+ (void)setMarkedText:(NSString*)text inTab:(TabID)tab;
+ (void)pressKey:(EngineKey)key shift:(BOOL)shift inTab:(TabID)tab;
+ (void)copyInTab:(TabID)tab;
+ (void)cutInTab:(TabID)tab;
+ (void)selectAllInTab:(TabID)tab;
+ (void)findInTab:(TabID)tab text:(NSString*)text;
+ (void)findNextInTab:(TabID)tab forward:(BOOL)forward;
+ (void)endFindInTab:(TabID)tab;

@end

NS_ASSUME_NONNULL_END
