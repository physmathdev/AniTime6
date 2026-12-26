//
//  AniTime6 — iOS 6 port of AniTime
//
//  Uses the original AniTime animated GIFs (one character per digit) from
//  /Library/Application Support/AniTime6/animated/ and decodes their frames
//  and per-frame delays with ImageIO, which is available on iOS 6.
//
//  The original iOS 6 lock screen top bar is kept visible.  Only the stock
//  lock screen time/date labels are hidden; the anime clock is drawn on top
//  of the bar, while the wallpaper, unlock slider, notifications and camera
//  grabber keep working normally.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>
#include <substrate.h>

static NSString *const kATAssetsDir = @"/Library/Application Support/AniTime6";
static NSString *const kATPrefsPath = @"/var/mobile/Library/Preferences/com.physmath.anitime6.plist";
static const NSInteger kATClockTag = 0x41544D36; // "ATM6"

static NSString *ATAssetPath(NSString *relative) {
    return [kATAssetsDir stringByAppendingPathComponent:relative];
}

// Read an object ivar without invoking a lazy getter.  SBAwayView's
// -dateHeaderView creates and displays SBAwayDateView on demand, so using
// valueForKey: from inside layoutSubviews can recurse into SpringBoard's
// own layout code (and other tweaks' hooks) during lock-screen setup.
static id ATReadIvar(id object, const char *name) {
    if (!object) return nil;
    Ivar ivar = class_getInstanceVariable([object class], name);
    if (!ivar) return nil;
    return object_getIvar(object, ivar);
}

static NSDictionary *gATSettings = nil;

static NSDictionary *ATSettings(void) {
    if (!gATSettings) {
        NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:kATPrefsPath];
        gATSettings = dict ? [dict copy] : [@{} retain];
    }
    return gATSettings;
}

static void ATReloadSettings(void) {
    NSDictionary *old = gATSettings;
    gATSettings = nil;
    [old release];
}

static NSMutableDictionary *gATGIFCache = nil;

static BOOL ATEnabled(void) {
    id value = [ATSettings() objectForKey:@"enabled"];
    return value ? [value boolValue] : YES;
}

static CGFloat ATClockHeight(void) {
    NSString *size = [ATSettings() objectForKey:@"clockSize"];
    CGFloat scale = 1.0f;
    if ([size isEqualToString:@"small"]) scale = 0.82f;
    else if ([size isEqualToString:@"compact"]) scale = 0.92f;
    return 72.0f * scale;
}

static CGFloat ATClockGap(void) {
    NSString *spacing = [ATSettings() objectForKey:@"spacing"];
    if ([spacing isEqualToString:@"veryTight"]) return -3.0f;
    if ([spacing isEqualToString:@"tight"]) return -1.5f;
    if ([spacing isEqualToString:@"wide"]) return 2.5f;
    return 0.0f;
}

static BOOL ATHidesDate(void) {
    id value = [ATSettings() objectForKey:@"hideDate"];
    return value ? [value boolValue] : NO;
}

static BOOL ATUsesStaticImages(void) {
    id style = [ATSettings() objectForKey:@"style"];
    return [style isKindOfClass:[NSString class]] && [style isEqualToString:@"static"];
}

#pragma mark - GIF loading

@interface ATGIF : NSObject {
    NSArray *_images;       // CGImageRefs wrapped as id
    NSArray *_keyTimes;     // NSNumber, matching _images
    NSTimeInterval _duration;
    CGSize _size;
}
@property (nonatomic, readonly) NSArray *images;
@property (nonatomic, readonly) NSArray *keyTimes;
@property (nonatomic, readonly) NSTimeInterval duration;
@property (nonatomic, readonly) CGSize size;
+ (ATGIF *)gifNamed:(NSString *)name;
+ (void)clearCache;
@end

@implementation ATGIF

@synthesize images = _images, keyTimes = _keyTimes, duration = _duration, size = _size;

+ (ATGIF *)gifNamed:(NSString *)name {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gATGIFCache = [[NSMutableDictionary alloc] init];
    });

    @synchronized (gATGIFCache) {
        ATGIF *cached = [gATGIFCache objectForKey:name];
        if (cached) return cached;

        NSString *folder = ATUsesStaticImages() ? @"static" : @"animated";
        NSString *path = ATAssetPath([NSString stringWithFormat:@"%@/%@.gif", folder, name]);
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) return nil;

        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        if (!source) return nil;

        size_t count = CGImageSourceGetCount(source);
        if (count == 0) {
            CFRelease(source);
            return nil;
        }

        NSMutableArray *images = [NSMutableArray arrayWithCapacity:count];
        NSMutableArray *delays = [NSMutableArray arrayWithCapacity:count];
        NSTimeInterval total = 0.0;
        CGSize firstSize = CGSizeZero;

        for (size_t i = 0; i < count; i++) {
            CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, i, NULL);
            if (!cgImage) continue;
            if (CGSizeEqualToSize(firstSize, CGSizeZero)) {
                firstSize = CGSizeMake((CGFloat)CGImageGetWidth(cgImage),
                                       (CGFloat)CGImageGetHeight(cgImage));
            }
            [images addObject:(__bridge id)cgImage];
            CGImageRelease(cgImage);

            double delay = 0.1;
            CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(source, i, NULL);
            if (props) {
                CFDictionaryRef gifDict = (CFDictionaryRef)CFDictionaryGetValue(props, kCGImagePropertyGIFDictionary);
                if (gifDict && CFGetTypeID(gifDict) == CFDictionaryGetTypeID()) {
                    CFNumberRef number = (CFNumberRef)CFDictionaryGetValue(gifDict, kCGImagePropertyGIFUnclampedDelayTime);
                    if (!number) {
                        number = (CFNumberRef)CFDictionaryGetValue(gifDict, kCGImagePropertyGIFDelayTime);
                    }
                    if (number && CFGetTypeID(number) == CFNumberGetTypeID()) {
                        CFNumberGetValue(number, kCFNumberDoubleType, &delay);
                    }
                }
                CFRelease(props);
            }
            if (delay < 0.02) delay = 0.1;
            [delays addObject:@(delay)];
            total += delay;
        }
        CFRelease(source);

        if (images.count == 0) return nil;

        NSMutableArray *keyTimes = nil;
        if (images.count > 1) {
            keyTimes = [NSMutableArray arrayWithCapacity:images.count + 1];
            double cursor = 0.0;
            for (NSNumber *delay in delays) {
                [keyTimes addObject:@(cursor / total)];
                cursor += [delay doubleValue];
            }
            [keyTimes addObject:@(1.0f)];
            // Repeat the first frame at the end of the discrete keyframe list
            // so its last real frame keeps its full delay before looping.
            [images addObject:[images objectAtIndex:0]];
        }

        ATGIF *gif = [[ATGIF alloc] init];
        gif->_images = [images copy];
        gif->_keyTimes = [keyTimes copy];
        gif->_duration = total > 0.0 ? total : 1.0;
        gif->_size = firstSize;
        [gATGIFCache setObject:gif forKey:name];
        [gif release];
        return [gATGIFCache objectForKey:name];
    }
}

+ (void)clearCache {
    @synchronized (gATGIFCache) {
        [gATGIFCache removeAllObjects];
    }
}

- (void)dealloc {
    [_images release];
    [_keyTimes release];
    [super dealloc];
}

@end

#pragma mark - Animated digit view

@interface ATDigitView : UIView {
    CALayer *_imageLayer;
    NSString *_currentName;
}
- (void)setImageName:(NSString *)name;
- (void)reload;
- (void)startAnimating;
- (void)stopAnimating;
@end

@implementation ATDigitView

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;
    self.userInteractionEnabled = NO;
    self.clipsToBounds = NO;

    _imageLayer = [CALayer layer];
    _imageLayer.frame = self.bounds;
    _imageLayer.contentsGravity = kCAGravityResizeAspect;
    _imageLayer.magnificationFilter = kCAFilterNearest;
    _imageLayer.minificationFilter = kCAFilterNearest;
    _imageLayer.contentsScale = [[UIScreen mainScreen] scale];
    [self.layer addSublayer:_imageLayer];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _imageLayer.frame = self.bounds;
}

- (void)setImageName:(NSString *)name {
    if (!name || [_currentName isEqualToString:name]) return;
    [_currentName release];
    _currentName = [name copy];

    ATGIF *gif = [ATGIF gifNamed:name];
    if (!gif || gif.images.count == 0) return;
    [_imageLayer removeAnimationForKey:@"gif"];
    _imageLayer.contents = [gif.images objectAtIndex:0];
    [self startAnimating];
}

- (void)reload {
    if (!_currentName) return;
    [_imageLayer removeAnimationForKey:@"gif"];
    ATGIF *gif = [ATGIF gifNamed:_currentName];
    if (!gif || gif.images.count == 0) return;
    _imageLayer.contents = [gif.images objectAtIndex:0];
    [self startAnimating];
}

- (void)startAnimating {
    if (!_currentName) return;
    ATGIF *gif = [ATGIF gifNamed:_currentName];
    if (!gif || gif.images.count <= 1) return;
    [_imageLayer removeAnimationForKey:@"gif"];

    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"contents"];
    animation.values = gif.images;
    animation.keyTimes = gif.keyTimes;
    animation.duration = gif.duration;
    animation.repeatCount = HUGE_VALF;
    animation.calculationMode = kCAAnimationDiscrete;
    animation.fillMode = kCAFillModeForwards;
    animation.removedOnCompletion = NO;
    [_imageLayer addAnimation:animation forKey:@"gif"];
}

- (void)stopAnimating {
    [_imageLayer removeAnimationForKey:@"gif"];
    if (_currentName) {
        ATGIF *gif = [ATGIF gifNamed:_currentName];
        if (gif.images.count > 0) {
            _imageLayer.contents = [gif.images objectAtIndex:0];
        }
    }
}

- (void)dealloc {
    [_currentName release];
    [super dealloc];
}

@end

#pragma mark - Clock view

@interface ATClockView : UIView {
    UILabel *_dateLabel;
    NSArray *_slots;
    ATDigitView *_colonView;
    NSTimer *_timer;
    NSDateFormatter *_timeFormatter;
    NSDateFormatter *_dateFormatter;
    NSString *_lastTime;
    NSString *_lastDate;
    BOOL _running;
    BOOL _mediaControlsVisible;
    CGFloat _verticalOffset;
}
- (void)start;
- (void)stop;
- (void)reloadSettings;
- (void)setMediaControlsVisible:(BOOL)visible;
@end

@implementation ATClockView

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;
    self.clipsToBounds = NO;
    self.userInteractionEnabled = NO;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    _dateLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _dateLabel.backgroundColor = [UIColor clearColor];
    _dateLabel.textAlignment = NSTextAlignmentCenter;
    _dateLabel.textColor = [UIColor colorWithWhite:0.995f alpha:1.0f];
    NSString *dateFontName = @"HelveticaNeue-Light";
    UIFont *dateFont = [UIFont fontWithName:dateFontName size:17.0f];
    if (!dateFont) dateFont = [UIFont fontWithName:@"HelveticaNeue" size:17.0f];
    if (!dateFont) dateFont = [UIFont systemFontOfSize:17.0f];
    _dateLabel.font = dateFont;
    _dateLabel.adjustsFontSizeToFitWidth = YES;
    _dateLabel.minimumScaleFactor = 0.7f;
    _dateLabel.numberOfLines = 1;
    _dateLabel.layer.shadowColor = [UIColor blackColor].CGColor;
    _dateLabel.layer.shadowOpacity = 0.65f;
    _dateLabel.layer.shadowRadius = 1.6f;
    _dateLabel.layer.shadowOffset = CGSizeMake(0.0f, 1.0f);
    _dateLabel.hidden = ATHidesDate();
    [self addSubview:_dateLabel];

    NSMutableArray *slots = [NSMutableArray arrayWithCapacity:4];
    for (NSInteger i = 0; i < 4; i++) {
        ATDigitView *digit = [[ATDigitView alloc] initWithFrame:CGRectZero];
        [slots addObject:digit];
        [self addSubview:digit];
        [digit release];
    }
    _slots = [slots copy];

    _colonView = [[ATDigitView alloc] initWithFrame:CGRectZero];
    [self addSubview:_colonView];
    [_colonView setImageName:@"colon"];

    _timeFormatter = [[NSDateFormatter alloc] init];
    [_timeFormatter setLocale:[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"]];
    NSString *timeFormat = [ATSettings() objectForKey:@"timeFormat"];
    if ([timeFormat isEqualToString:@"12h"]) {
        [_timeFormatter setDateFormat:@"hhmm"];
    } else {
        [_timeFormatter setDateFormat:@"HHmm"];
    }

    _dateFormatter = [[NSDateFormatter alloc] init];
    NSLocale *locale = [NSLocale currentLocale];
    [_dateFormatter setLocale:locale];
    NSString *dateFormat = [NSDateFormatter dateFormatFromTemplate:@"EEEEdMMMM"
                                                           options:0
                                                            locale:locale];
    [_dateFormatter setDateFormat:dateFormat ?: @"EEEE, d MMMM"];

    return self;
}

- (void)dealloc {
    [_timer invalidate];
    [_timer release];
    [_slots release];
    [_colonView release];
    [_dateLabel release];
    [_timeFormatter release];
    [_dateFormatter release];
    [_lastTime release];
    [_lastDate release];
    [super dealloc];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    (void)H;

    CGFloat digitHeight = ATClockHeight();
    CGFloat scale = digitHeight / 200.0f;
    CGFloat digitWidth = 90.0f * scale;
    CGFloat colonWidth = 46.0f * scale;
    CGFloat gap = ATClockGap();
    CGFloat totalWidth = digitWidth * 4.0f + colonWidth + gap * 4.0f;
    CGFloat x = floorf((W - totalWidth) * 0.5f);

    CGFloat top = (ATHidesDate() ? 25.0f : 39.0f) + _verticalOffset;
    _dateLabel.frame = CGRectMake(floorf((W - 300.0f) * 0.5f),
                                  18.0f + _verticalOffset, 300.0f, 20.0f);

    // Order: digit 0, digit 1, colon, digit 2, digit 3.
    for (NSInteger i = 0; i < 4; i++) {
        if (i == 2) {
            _colonView.frame = CGRectMake(x, top, colonWidth, digitHeight);
            x += colonWidth + gap;
        }
        ATDigitView *slot = [_slots objectAtIndex:i];
        slot.frame = CGRectMake(x, top, digitWidth, digitHeight);
        x += digitWidth + gap;
    }
}

- (CGFloat)mediaControlsBottom {
    UIView *away = self.superview;
    if (!away) return 0.0f;

    id dateHeader = ATReadIvar(away, "_dateHeaderView");
    id controls = ATReadIvar(dateHeader, "_controlsView");
    if ([controls isKindOfClass:[UIView class]]) {
        UIView *controlsView = (UIView *)controls;
        CGRect controlsFrame = [controlsView convertRect:controlsView.bounds toView:self];
        if (!CGRectIsNull(controlsFrame) && controlsFrame.size.height > 1.0f) {
            return CGRectGetMaxY(controlsFrame);
        }
    }

    // Let the caller use its conservative fallback if the controls view is
    // not available yet.
    return 0.0f;
}

- (void)setMediaControlsVisible:(BOOL)visible {
    CGFloat offset = 0.0f;
    if (visible) {
        CGFloat controlsBottom = [self mediaControlsBottom];
        if (controlsBottom <= 1.0f) controlsBottom = 145.0f;
        CGFloat baseTop = ATHidesDate() ? 25.0f : 18.0f;
        offset = controlsBottom + 8.0f - baseTop;
        if (offset < 8.0f) offset = 8.0f;
    }

    if (_mediaControlsVisible == visible && _verticalOffset == offset) return;
    _mediaControlsVisible = visible;
    _verticalOffset = offset;
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void)updateClockAnimated:(BOOL)animated {
    NSDate *now = [NSDate date];
    NSString *time = [_timeFormatter stringFromDate:now];

    if (![_lastTime isEqualToString:time]) {
        BOOL first = (_lastTime == nil);
        [_lastTime release];
        _lastTime = [time copy];

        for (NSInteger i = 0; i < 4; i++) {
            NSString *digit = [time substringWithRange:NSMakeRange(i, 1)];
            ATDigitView *slot = [_slots objectAtIndex:i];
            if (first || !animated) {
                [slot setImageName:digit];
            } else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.04 * i * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    if (!self->_running) return;
                    ATDigitView *target = [self->_slots objectAtIndex:i];
                    [target setImageName:digit];
                });
            }
        }
    }

    NSString *dateText = [_dateFormatter stringFromDate:now];
    if (dateText.length > 0) {
        dateText = [[[dateText substringToIndex:1] uppercaseString]
                    stringByAppendingString:[dateText substringFromIndex:1]];
    }
    if (![_lastDate isEqualToString:dateText]) {
        BOOL firstDate = (_lastDate == nil);
        [_lastDate release];
        _lastDate = [dateText copy];
        _dateLabel.text = dateText;
        if (!firstDate && _running) {
            _dateLabel.alpha = 0.0f;
            [UIView animateWithDuration:0.35f animations:^{
                self->_dateLabel.alpha = 1.0f;
            }];
        }
    }
}

- (void)tick:(NSTimer *)timer {
    [self updateClockAnimated:YES];
}

- (void)start {
    if (_running) return;
    _running = YES;
    [_dateLabel setHidden:ATHidesDate()];
    _dateLabel.alpha = 1.0f;
    [self updateClockAnimated:NO];
    for (ATDigitView *slot in _slots) [slot startAnimating];
    [_colonView startAnimating];

    [_timer invalidate];
    [_timer release];
    _timer = [[NSTimer timerWithTimeInterval:1.0
                                      target:self
                                    selector:@selector(tick:)
                                    userInfo:nil
                                     repeats:YES] retain];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)stop {
    if (!_running) return;
    _running = NO;
    [_timer invalidate];
    [_timer release];
    _timer = nil;
    for (ATDigitView *slot in _slots) [slot stopAnimating];
    [_colonView stopAnimating];
    [_lastTime release];
    _lastTime = nil;
    [_lastDate release];
    _lastDate = nil;
}

- (void)reloadSettings {
    [ATGIF clearCache];

    NSString *timeFormat = [ATSettings() objectForKey:@"timeFormat"];
    [_timeFormatter setDateFormat:([timeFormat isEqualToString:@"12h"] ? @"hhmm" : @"HHmm")];
    _dateLabel.hidden = ATHidesDate();
    _dateLabel.alpha = 1.0f;

    for (ATDigitView *slot in _slots) [slot reload];
    [_colonView reload];

    [_lastTime release];
    _lastTime = nil;
    [_lastDate release];
    _lastDate = nil;
    [self setNeedsLayout];
    [self setMediaControlsVisible:_mediaControlsVisible];
    [self updateClockAnimated:NO];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        [self start];
    } else {
        [self stop];
    }
}

@end

#pragma mark - SpringBoard integration

static void ATSetViewsOfClassHidden(UIView *view, NSString *className, BOOL hidden, UIView *keep, NSInteger depth) {
    if (!view || depth > 5) return;
    for (UIView *sub in view.subviews) {
        if (sub == keep) continue;
        if ([NSStringFromClass([sub class]) isEqualToString:className]) {
            sub.hidden = hidden;
        } else {
            ATSetViewsOfClassHidden(sub, className, hidden, keep, depth + 1);
        }
    }
}

static void ATSetStockLabelsHiddenOnDateView(id dateView, BOOL hidden) {
    if (!dateView) return;
    id labels[2] = {
        ATReadIvar(dateView, "_timeLabel"),
        ATReadIvar(dateView, "_dateAndTetheringLabel")
    };
    for (NSInteger i = 0; i < 2; i++) {
        id label = labels[i];
        if ([label isKindOfClass:[UIView class]]) {
            ((UIView *)label).hidden = hidden;
        }
    }
}

static BOOL ATDateViewIsShowingControls(id dateView) {
    if (dateView && [dateView respondsToSelector:@selector(isShowingControls)]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(dateView, @selector(isShowingControls));
    }
    return NO;
}

static void ATSetStockClockLabelsHidden(UIView *away, BOOL hidden) {
    id topBar = ATReadIvar(away, "_topBar");
    if ([topBar isKindOfClass:[UIView class]]) {
        ((UIView *)topBar).hidden = NO;
    }
    id header = ATReadIvar(away, "_headerContainerView");
    if ([header isKindOfClass:[UIView class]]) {
        ((UIView *)header).hidden = NO;
    }

    // Hide the stock time/date labels directly through their ivars and use
    // TPLCDTextView as a fallback for any other stock lock-screen labels.
    id dateHeader = ATReadIvar(away, "_dateHeaderView");
    ATSetStockLabelsHiddenOnDateView(dateHeader, hidden);
    ATSetViewsOfClassHidden(away, @"TPLCDTextView", hidden, nil, 0);
}

static UIView *ATFindViewOfClass(UIView *view, NSString *className, NSInteger depth) {
    if (!view || depth > 6) return nil;
    if ([NSStringFromClass([view class]) isEqualToString:className]) return view;
    for (UIView *sub in view.subviews) {
        UIView *match = ATFindViewOfClass(sub, className, depth + 1);
        if (match) return match;
    }
    return nil;
}

static UIView *ATFindAwayView(void) {
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        UIView *away = ATFindViewOfClass(window, @"SBAwayView", 0);
        if (away) return away;
    }
    return nil;
}

// The iOS 6 media controls (double-press Home on the lock screen) are drawn
// inside SBAwayDateView, in the same top-bar area as our clock.  Keep the
// anime clock visible, but slide it below the media controls so both fit.
static void ATSyncClockVisibilityForAwayView(UIView *away) {
    if (!away) return;
    ATClockView *clock = (ATClockView *)[away viewWithTag:kATClockTag];
    if (!clock) return;

    id dateHeader = ATReadIvar(away, "_dateHeaderView");
    [clock setMediaControlsVisible:ATDateViewIsShowingControls(dateHeader)];
}

static void ATInstallInAwayView(id awayObj) {
    if (!ATEnabled()) return;
    UIView *away = (UIView *)awayObj;
    if (!away) return;

    ATClockView *clock = (ATClockView *)[away viewWithTag:kATClockTag];
    if (!clock) {
        clock = [[ATClockView alloc] initWithFrame:away.bounds];
        clock.tag = kATClockTag;
        [away addSubview:clock];
        [clock release];
    } else {
        if (!CGRectEqualToRect(clock.frame, away.bounds)) {
            clock.frame = away.bounds;
        }
        // Keep the animated clock above the top bar, but keep the iOS 6 bar
        // itself visible behind it.
        if ([away.subviews lastObject] != clock) {
            [away bringSubviewToFront:clock];
        }
    }

    // Restore the stock iOS 6 top bar/header chrome, then hide only its
    // stock time/date text so our clock can draw on top of the bar.
    ATSetStockClockLabelsHidden(away, YES);
    ATSyncClockVisibilityForAwayView(away);
}

static void ATApplyPreferences(void) {
    UIView *away = ATFindAwayView();
    if (!away) return;

    if (!ATEnabled()) {
        ATClockView *clock = (ATClockView *)[away viewWithTag:kATClockTag];
        if (clock) {
            [clock stop];
            [clock removeFromSuperview];
        }
        ATSetStockClockLabelsHidden(away, NO);
        return;
    }

    ATInstallInAwayView(away);
    ATClockView *clock = (ATClockView *)[away viewWithTag:kATClockTag];
    [clock reloadSettings];
}

static void ATPreferencesChanged(CFNotificationCenterRef center, void *observer,
                                 CFStringRef name, const void *object,
                                 CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        ATReloadSettings();
        ATApplyPreferences();
    });
}

__attribute__((constructor)) static void ATInitialize(void) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    NULL,
                                    ATPreferencesChanged,
                                    (CFStringRef)@"com.physmath.anitime6/preferences.changed",
                                    NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
}

%hook SBAwayView

- (void)layoutSubviews {
    %orig;
    ATInstallInAwayView(self);
}

- (void)didMoveToWindow {
    %orig;
    ATInstallInAwayView(self);
}

- (void)showMediaControls {
    %orig;
    ATSyncClockVisibilityForAwayView((UIView *)self);
}

- (void)hideMediaControls {
    %orig;
    ATSyncClockVisibilityForAwayView((UIView *)self);
}

%end

%hook SBAwayDateView

// SBAwayDateView updates the stock clock labels on every minute tick and
// explicitly unhides them.  Re-hide them after the original update, otherwise
// the stock date appears below the anime clock once the minute changes.
- (void)update {
    %orig;
    if (ATEnabled()) {
        ATSetStockLabelsHiddenOnDateView(self, YES);
        ATSyncClockVisibilityForAwayView(ATFindAwayView());
    }
}

- (void)setIsShowingControls:(BOOL)showing {
    %orig;
    if (ATEnabled()) {
        ATSetStockLabelsHiddenOnDateView(self, YES);
    }
    ATSyncClockVisibilityForAwayView(ATFindAwayView());
}

- (void)setVisible:(BOOL)visible {
    %orig;
    if (ATEnabled()) {
        ATSetStockLabelsHiddenOnDateView(self, YES);
    }
    ATSyncClockVisibilityForAwayView(ATFindAwayView());
}

%end
