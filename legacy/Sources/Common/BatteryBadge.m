// BatteryBadge.m: a battery indicator (glyph + percentage) where the status bar's battery would be.
// The app hides the status bar, so this draws its own in the top-right corner, above every view and modal page.
// Self-contained: adding the file to the Makefile's _FILES is all it needs (it installs itself at launch).
// Same file in DeskDash, PrintDeck, SideScreen and Switchboard; keep the copies identical.
//
// The level comes from IOKit's power-source info (IOPSCopyPowerSourcesInfo, the same source BS4iOS reads),
// which gives whole percent; UIDevice's batteryLevel (5 % steps) is the fallback. Touches pass through it.
// It hides itself whenever the app shows the real status bar.

#import <UIKit/UIKit.h>
#include <dlfcn.h>

static const CGFloat BBWidth = 76, BBHeight = 20;

@interface BatteryBadgeView : UIView
@property (nonatomic) int percent;          // -1 = unknown (draws nothing)
@property (nonatomic) BOOL external, charging;
@end

static UIWindow *BBWindow;
static BatteryBadgeView *BBView;

// Whole percent, plugged in, charging. NO if no source answered.
static BOOL BBRead(int *percent, BOOL *external, BOOL *charging) {
	static CFTypeRef (*copyInfo)(void);
	static CFArrayRef (*copyList)(CFTypeRef);
	static CFDictionaryRef (*getDesc)(CFTypeRef, CFTypeRef);
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
		if (!iokit) return;
		copyInfo = (CFTypeRef (*)(void))dlsym(iokit, "IOPSCopyPowerSourcesInfo");
		copyList = (CFArrayRef (*)(CFTypeRef))dlsym(iokit, "IOPSCopyPowerSourcesList");
		getDesc = (CFDictionaryRef (*)(CFTypeRef, CFTypeRef))dlsym(iokit, "IOPSGetPowerSourceDescription");
	});
	BOOL found = NO;
	if (copyInfo && copyList && getDesc) {
		CFTypeRef info = copyInfo();
		CFArrayRef list = info ? copyList(info) : NULL;
		for (CFIndex i = 0; list && i < CFArrayGetCount(list) && !found; i++) {
			NSDictionary *d = (__bridge NSDictionary *)getDesc(info, CFArrayGetValueAtIndex(list, i));
			NSNumber *cur = [d objectForKey:@"Current Capacity"], *max = [d objectForKey:@"Max Capacity"];
			if (![cur isKindOfClass:[NSNumber class]] || ![max isKindOfClass:[NSNumber class]] || [max intValue] <= 0) continue;
			*percent = MAX(0, MIN(100, (int)lroundf([cur floatValue] * 100.0f / [max floatValue])));
			*external = [[d objectForKey:@"Power Source State"] isEqual:@"AC Power"];
			*charging = [[d objectForKey:@"Is Charging"] boolValue];
			found = YES;
		}
		if (list) CFRelease(list);
		if (info) CFRelease(info);
	}
	if (!found) {
		UIDevice *dev = [UIDevice currentDevice];
		if (dev.batteryLevel < 0) return NO;
		*percent = (int)lroundf(dev.batteryLevel * 100.0f);
		*charging = dev.batteryState == UIDeviceBatteryStateCharging;
		*external = *charging || dev.batteryState == UIDeviceBatteryStateFull;
	}
	return YES;
}

@implementation BatteryBadgeView

- (void)drawRect:(CGRect)rect {
	if (self.percent < 0) return;
	CGContextRef ctx = UIGraphicsGetCurrentContext();
	UIColor *ink = [UIColor colorWithWhite:1.0f alpha:0.85f];
	CGFloat level = self.percent / 100.0f;

	// The battery: 22x10 body + 2x4 nub, 5 pt from the right edge, like iOS 5's.
	CGFloat right = self.bounds.size.width - 5, midY = floorf(self.bounds.size.height / 2);
	CGRect body = CGRectMake(right - 2 - 22, midY - 5, 22, 10);
	[ink setStroke];
	CGContextSetLineWidth(ctx, 1);
	CGContextStrokeRect(ctx, CGRectInset(body, 0.5f, 0.5f));
	[ink setFill];
	CGContextFillRect(ctx, CGRectMake(CGRectGetMaxX(body), midY - 2, 2, 4));
	UIColor *fill = self.charging ? [UIColor colorWithRed:0.30f green:0.85f blue:0.39f alpha:1]
		: (!self.external && self.percent <= 20) ? [UIColor colorWithRed:1.0f green:0.27f blue:0.23f alpha:1] : ink;
	[fill setFill];
	CGRect inside = CGRectInset(body, 2, 2);
	inside.size.width = MAX(1, roundf(inside.size.width * level));
	CGContextFillRect(ctx, inside);

	// Plugged in: a lightning bolt between the number and the battery.
	CGFloat x = body.origin.x - 3;
	if (self.external) {
		CGFloat bx = x - 7, by = midY - 6;
		CGContextBeginPath(ctx);
		CGContextMoveToPoint(ctx, bx + 4.5f, by);
		CGContextAddLineToPoint(ctx, bx, by + 7);
		CGContextAddLineToPoint(ctx, bx + 3, by + 7);
		CGContextAddLineToPoint(ctx, bx + 2, by + 12);
		CGContextAddLineToPoint(ctx, bx + 7, by + 5);
		CGContextAddLineToPoint(ctx, bx + 4, by + 5);
		CGContextClosePath(ctx);
		[ink setFill];
		CGContextFillPath(ctx);
		x = bx - 3;
	}

	NSString *text = [NSString stringWithFormat:@"%d%%", self.percent];
	UIFont *font = [UIFont boldSystemFontOfSize:12];
	CGSize size = [text sizeWithFont:font];
	[ink setFill];
	[text drawAtPoint:CGPointMake(x - ceilf(size.width), roundf(midY - size.height / 2)) withFont:font];
}

// Where the badge goes: top-right of the interface, whatever way up the app is.
+ (void)layout {
	UIApplication *app = [UIApplication sharedApplication];
	CGSize screen = [UIScreen mainScreen].bounds.size;   // portrait, as the panel is wired
	UIInterfaceOrientation o = app.statusBarOrientation;
	CGFloat angle = 0, width = screen.width;
	CGPoint origin = CGPointZero;                          // the interface's top-left, in screen points
	switch (o) {
		case UIInterfaceOrientationLandscapeLeft:  angle = -M_PI_2; origin = CGPointMake(0, screen.height); width = screen.height; break;
		case UIInterfaceOrientationLandscapeRight: angle = M_PI_2;  origin = CGPointMake(screen.width, 0); width = screen.height; break;
		case UIInterfaceOrientationPortraitUpsideDown: angle = M_PI; origin = CGPointMake(screen.width, screen.height); break;
		default: break;
	}
	CGPoint c = CGPointMake(width - BBWidth / 2, BBHeight / 2);  // badge centre, interface points
	CGPoint s = CGPointMake(origin.x + c.x * cosf(angle) - c.y * sinf(angle), origin.y + c.x * sinf(angle) + c.y * cosf(angle));
	BOOL sideways = UIInterfaceOrientationIsLandscape(o);
	CGSize box = sideways ? CGSizeMake(BBHeight, BBWidth) : CGSizeMake(BBWidth, BBHeight);
	BBWindow.frame = CGRectMake(s.x - box.width / 2, s.y - box.height / 2, box.width, box.height);
	BBView.transform = CGAffineTransformMakeRotation(angle);
	BBView.center = CGPointMake(box.width / 2, box.height / 2);
}

+ (void)refresh {
	int percent = -1;
	BOOL external = NO, charging = NO;
	if (!BBRead(&percent, &external, &charging)) percent = -1;
	[self layout];   // the orientation can settle after the app comes back to the front
	BBWindow.hidden = ![UIApplication sharedApplication].statusBarHidden || percent < 0;
	if (percent != BBView.percent || external != BBView.external || charging != BBView.charging) {
		BBView.percent = percent;
		BBView.external = external;
		BBView.charging = charging;
		[BBView setNeedsDisplay];
	}
}

+ (void)orientationWillChange:(NSNotification *)n { BBView.alpha = 0; }

+ (void)orientationDidChange:(NSNotification *)n {
	[self layout];
	[UIView animateWithDuration:0.25 delay:0.2 options:0 animations:^{ BBView.alpha = 1; } completion:nil];
}

+ (void)install:(NSNotification *)n {
	if (BBWindow) return;
	[UIDevice currentDevice].batteryMonitoringEnabled = YES;
	BBWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, BBWidth, BBHeight)];
	BBWindow.windowLevel = UIWindowLevelStatusBar;
	BBWindow.userInteractionEnabled = NO;
	BBWindow.backgroundColor = [UIColor clearColor];
	BBWindow.opaque = NO;
	BBView = [[BatteryBadgeView alloc] initWithFrame:CGRectMake(0, 0, BBWidth, BBHeight)];
	BBView.percent = -1;
	BBView.opaque = NO;
	BBView.backgroundColor = [UIColor clearColor];
	BBView.userInteractionEnabled = NO;
	[BBWindow addSubview:BBView];
	[self layout];
	[self refresh];

	NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
	for (NSString *name in [NSArray arrayWithObjects:UIDeviceBatteryLevelDidChangeNotification, UIDeviceBatteryStateDidChangeNotification,
	                        UIApplicationDidBecomeActiveNotification, nil])
		[nc addObserver:self selector:@selector(refresh) name:name object:nil];
	[nc addObserver:self selector:@selector(orientationWillChange:) name:UIApplicationWillChangeStatusBarOrientationNotification object:nil];
	[nc addObserver:self selector:@selector(orientationDidChange:) name:UIApplicationDidChangeStatusBarOrientationNotification object:nil];
	[NSTimer scheduledTimerWithTimeInterval:30 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
}

+ (void)load {
	@autoreleasepool {
		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(install:)
			name:UIApplicationDidFinishLaunchingNotification object:nil];
	}
}

@end
