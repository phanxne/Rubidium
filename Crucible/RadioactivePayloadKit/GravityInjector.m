//
//  GravityInjector.m
//  RadioactivePayloadKit
//
//  Injected into a target app by zsign's -l flag when "Variable Gravity" is
//  armed. Reads CrucibleVariableGravityEnabled from the host app's own
//  Info.plist and, if true, lets the phone's own tilt nudge the key
//  window's subviews around with UIKit Dynamics - the UI slides downhill.
//
//  Public API only: NSNotificationCenter for the activation hook,
//  CoreMotion for tilt, UIKit Dynamics for the actual physics. No
//  swizzling, no private headers.
//

#import <UIKit/UIKit.h>
#import <CoreMotion/CoreMotion.h>

@interface GravityInjectorController : NSObject
@property (nonatomic, strong) CMMotionManager *motionManager;
@property (nonatomic, strong) UIDynamicAnimator *animator;
@property (nonatomic, strong) UIGravityBehavior *gravity;
@property (nonatomic, strong) UICollisionBehavior *collision;
@property (nonatomic, weak) UIWindow *window;
- (void)attachToWindow:(UIWindow *)window;
@end

@implementation GravityInjectorController

- (void)attachToWindow:(UIWindow *)window {
    if (self.window == window) { return; }
    self.window = window;

    self.animator = [[UIDynamicAnimator alloc] initWithReferenceView:window];
    self.gravity = [[UIGravityBehavior alloc] initWithItems:@[]];
    self.collision = [[UICollisionBehavior alloc] initWithItems:@[]];
    self.collision.translatesReferenceBoundsIntoBoundary = YES;
    [self.animator addBehavior:self.gravity];
    [self.animator addBehavior:self.collision];

    // Only the window's direct subviews move - moving every leaf view in
    // the hierarchy would fight Auto Layout constraints on their content.
    for (UIView *subview in window.subviews) {
        [self.gravity addItem:subview];
        [self.collision addItem:subview];
    }

    if (!self.motionManager) {
        self.motionManager = [CMMotionManager new];
    }
    if (self.motionManager.deviceMotionAvailable && !self.motionManager.isDeviceMotionActive) {
        self.motionManager.deviceMotionUpdateInterval = 1.0 / 30.0;
        __weak typeof(self) weakSelf = self;
        [self.motionManager startDeviceMotionUpdatesToQueue:[NSOperationQueue mainQueue]
                                                  withHandler:^(CMDeviceMotion *motion, NSError *error) {
            if (!motion) { return; }
            // Gravity vector, x/y already in the device's own frame - this
            // is exactly "which way is down right now", including tilt.
            CGFloat gx = motion.gravity.x;
            CGFloat gy = -motion.gravity.y;
            [weakSelf.gravity setGravityDirection:CGVectorMake(gx, gy)];
        }];
    }
}

@end

static GravityInjectorController *gInjector;

static BOOL GravityInjectorEnabled(void) {
    NSNumber *flag = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CrucibleVariableGravityEnabled"];
    return flag.boolValue;
}

__attribute__((constructor))
static void GravityInjectorInit(void) {
    if (!GravityInjectorEnabled()) { return; }
    gInjector = [GravityInjectorController new];

    [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeKeyNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification *note) {
        UIWindow *window = (UIWindow *)note.object;
        if (![window isKindOfClass:[UIWindow class]]) { return; }
        [gInjector attachToWindow:window];
    }];
}
