//
//  AdInjector.m
//  RadioactivePayloadKit
//
//  Injected into a target app by zsign's -l flag when "Injected Ads" is
//  armed. Reads RubidiumInjectedAdsEnabled from the HOST app's own
//  Info.plist (not Rubidium's) and, if true, shows a fake retro pop-up ad on
//  a random-ish interval while the app is active.
//
//  Deliberately uses only public API: NSNotificationCenter for the
//  activation hook, dispatch_after for scheduling, plain UIKit views for the
//  banner. No method swizzling, no private headers - the joke does not need
//  either.
//

#import <UIKit/UIKit.h>

static BOOL AdInjectorEnabled(void) {
    NSNumber *flag = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"RubidiumInjectedAdsEnabled"];
    return flag.boolValue;
}

static void AdInjectorShowPopup(void) {
    UIWindowScene *scene = nil;
    for (UIScene *candidate in [UIApplication sharedApplication].connectedScenes) {
        if ([candidate isKindOfClass:[UIWindowScene class]] && candidate.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)candidate;
            break;
        }
    }
    if (!scene) { return; }

    UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
    window.windowLevel = UIWindowLevelAlert + 1;
    window.backgroundColor = UIColor.clearColor;

    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = UIColor.clearColor;
    window.rootViewController = root;

    UIView *banner = [[UIView alloc] initWithFrame:CGRectMake(20, 80, window.bounds.size.width - 40, 120)];
    banner.backgroundColor = [UIColor colorWithRed:0.05 green:0.02 blue:0.15 alpha:0.95];
    banner.layer.borderColor = [UIColor colorWithRed:1.0 green:0.1 blue:0.8 alpha:1.0].CGColor;
    banner.layer.borderWidth = 3;
    banner.layer.cornerRadius = 8;
    [root.view addSubview:banner];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectInset(banner.bounds, 12, 12)];
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    label.textColor = [UIColor colorWithRed:0.1 green:1.0 blue:0.4 alpha:1.0];
    label.font = [UIFont boldSystemFontOfSize:16];
    label.text = @"★ YOU ARE THE 1,000,000th VISITOR ★\nCLAIM YOUR PRIZE NOW";
    [banner addSubview:label];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(banner.bounds.size.width - 32, 4, 28, 28);
    [close setTitle:@"✕" forState:UIControlStateNormal];
    [close setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [banner addSubview:close];

    window.hidden = NO;
    window.alpha = 0;
    [UIView animateWithDuration:0.3 animations:^{ window.alpha = 1; }];

    static UIWindow *retained; // keep it alive until dismissed
    retained = window;

    void (^dismiss)(void) = ^{
        [UIView animateWithDuration:0.3 animations:^{ window.alpha = 0; }
                          completion:^(BOOL finished) { window.hidden = YES; retained = nil; }];
    };

    [close addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) { dismiss(); }]
    forControlEvents:UIControlEventTouchUpInside];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), dismiss);
}

static void AdInjectorScheduleNext(void) {
    if (!AdInjectorEnabled()) { return; }
    double delay = 8.0 + (arc4random_uniform(15000) / 1000.0); // 8-23s
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AdInjectorShowPopup();
        AdInjectorScheduleNext();
    });
}

__attribute__((constructor))
static void AdInjectorInit(void) {
    if (!AdInjectorEnabled()) { return; }
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification *note) {
        AdInjectorScheduleNext();
    }];
}
