/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "BrowserViewController.h"
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

static NSString* address_of(NSURL* url)
{
    if (![url.scheme isEqualToString:@"ladybird"])
        return url.absoluteString;
    // ladybird://open?url=<address> opens a page from another app.
    for (NSURLQueryItem* item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
        if ([item.name isEqualToString:@"url"] && ([item.value hasPrefix:@"http://"] || [item.value hasPrefix:@"https://"]))
            return item.value;
    }
    return nil;
}

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic) UIWindow* window;
@end

@implementation SceneDelegate

- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options
{
    if (![scene isKindOfClass:UIWindowScene.class])
        return;
    // There is one engine, whose pages this view controller shows, so it outlives the scene.
    static BrowserViewController* browser;
    if (!browser)
        browser = [BrowserViewController new];
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    self.window.rootViewController = browser;
    [self.window makeKeyAndVisible];

    // For tests: -OpenURL <address> among the arguments of the app.
    if (auto* address = [NSUserDefaults.standardUserDefaults stringForKey:@"OpenURL"])
        [browser openAddress:address];
    [self scene:scene openURLContexts:options.URLContexts];
}

- (void)scene:(UIScene*)scene openURLContexts:(NSSet<UIOpenURLContext*>*)contexts
{
    for (UIOpenURLContext* context in contexts) {
        if (auto* address = address_of(context.URL))
            [(BrowserViewController*)self.window.rootViewController openAddress:address];
    }
}

@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)options
{
    // Pages play like any media app does: the silent switch does not mute them.
    [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    return YES;
}

// NB: This is not left to the Info.plist, which is not ours when another app hosts this one.
- (UISceneConfiguration*)application:(UIApplication*)application configurationForConnectingSceneSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options
{
    auto* configuration = [[UISceneConfiguration alloc] initWithName:nil sessionRole:session.role];
    configuration.delegateClass = SceneDelegate.class;
    return configuration;
}

@end

int main(int argc, char** argv)
{
#if TARGET_OS_SIMULATOR
    // For the tests, which cannot redirect the output of the app.
    if (auto* log = getenv("LADYBIRD_LOG"))
        freopen(log, "w", stderr);
#endif
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class));
    }
}
