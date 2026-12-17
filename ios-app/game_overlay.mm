#import "game_overlay.h"
#import "arabic_lang.h"
#import "game_settings.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <mach/mach.h>
#include <sys/resource.h>

#include <SDL3/SDL.h>
#include <rex/gpu/graphics_system.h>
#include <rex/settings_registry.h>

#include <dlfcn.h>

extern "C" uint64_t ReXGpuBusyNanoseconds();
extern "C" void LegoMarvelSetTrueFullscreen(bool enabled, float screen_aspect);

namespace {
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

constexpr NSInteger kLeftTrigger = SDL_GAMEPAD_BUTTON_COUNT;
constexpr NSInteger kRightTrigger = SDL_GAMEPAD_BUTTON_COUNT + 1;
constexpr NSInteger kMoveStick = SDL_GAMEPAD_BUTTON_COUNT + 2;
constexpr NSInteger kLookStick = SDL_GAMEPAD_BUTTON_COUNT + 3;
constexpr auto kLetterboxSetting = "gpu.xenos.present_letterbox";

template <typename Function>
Function MetalFunction(const char* name) {
  static void* const driver = [] {
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath
        stringByAppendingPathComponent:@"librexgpu-xenos-metal.dylib"];
    return dlopen(path.fileSystemRepresentation, RTLD_NOLOAD | RTLD_LAZY);
  }();
  return driver ? reinterpret_cast<Function>(dlsym(driver, name)) : nullptr;
}

NSString* const kDisplayModePreference = @"DisplayModeV2";  // 0=16:9, 1=True Wide (default), 2=Stretch
NSString* const kTouchLayoutPreference = @"TouchLayout";
NSString* const kHideStatsPreference = @"HidePerformanceHUD";

CGPoint KeepControlInside(CGPoint center, CGSize size, CGRect area) {
  const CGFloat halfWidth = std::min(size.width, CGRectGetWidth(area)) / 2;
  const CGFloat halfHeight = std::min(size.height, CGRectGetHeight(area)) / 2;
  return CGPointMake(
      std::clamp(center.x, CGRectGetMinX(area) + halfWidth, CGRectGetMaxX(area) - halfWidth),
      std::clamp(center.y, CGRectGetMinY(area) + halfHeight, CGRectGetMaxY(area) - halfHeight));
}

double CpuSeconds() {
  rusage usage{};
  if (getrusage(RUSAGE_SELF, &usage) != 0) {
    return -1.0;
  }
  return usage.ru_utime.tv_sec + usage.ru_stime.tv_sec +
         (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1'000'000.0;
}

double MemoryMiB() {
  task_vm_info_data_t info{};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) !=
          KERN_SUCCESS ||
      count < TASK_VM_INFO_REV1_COUNT) {
    return -1.0;
  }
  return static_cast<double>(info.phys_footprint) / (1024 * 1024);
}

NSString* Percentage(double value) {
  return value < 0 ? @"--" : [NSString stringWithFormat:@"%.0f%%", std::clamp(value, 0.0, 100.0)];
}

NSString* ThermalLabel(NSProcessInfoThermalState state) {
  switch (state) {
    case NSProcessInfoThermalStateNominal:
      return legomarvel_lang::Tr(@"طبيعي", @"Normal");
    case NSProcessInfoThermalStateFair:
      return legomarvel_lang::Tr(@"دافئ", @"Warm");
    case NSProcessInfoThermalStateSerious:
      return legomarvel_lang::Tr(@"حار", @"Hot");
    case NSProcessInfoThermalStateCritical:
      return legomarvel_lang::Tr(@"حرج", @"Critical");
  }
  return @"--";
}

void DrawGlossyStud(CGContextRef ctx, CGRect rect, UIColor* topColor, UIColor* bottomColor,
                    BOOL pressed, BOOL editing) {
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  const CGRect outer = CGRectInset(rect, 2.0, 2.0);
  const CGFloat radius = CGRectGetWidth(outer) * 0.5;
  const CGPoint center = CGPointMake(CGRectGetMidX(outer), CGRectGetMidY(outer));

  // Drop shadow / LEGO base rim
  CGContextSaveGState(ctx);
  CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0 alpha:0.55].CGColor);
  CGContextFillEllipseInRect(ctx, CGRectOffset(outer, 0, 1.5));
  CGContextRestoreGState(ctx);

  // Outer LEGO plate circle gradient
  CGContextSaveGState(ctx);
  CGContextAddEllipseInRect(ctx, outer);
  CGContextClip(ctx);
  NSArray* colors = @[(__bridge id)topColor.CGColor, (__bridge id)bottomColor.CGColor];
  CGFloat locs[] = {0.0, 1.0};
  CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locs);
  CGContextDrawLinearGradient(ctx, grad, CGPointMake(center.x, CGRectGetMinY(outer)),
                              CGPointMake(center.x, CGRectGetMaxY(outer)), 0);
  CGGradientRelease(grad);
  CGContextRestoreGState(ctx);

  // Outer plastic bevel rim
  CGContextSetStrokeColorWithColor(
      ctx, [UIColor colorWithWhite:1.0 alpha:(editing ? 0.90 : (pressed ? 0.85 : 0.42))].CGColor);
  CGContextSetLineWidth(ctx, editing ? 2.2 : 1.5);
  CGContextStrokeEllipseInRect(ctx, CGRectInset(outer, 0.75, 0.75));

  // Raised inner circular LEGO stud (72% diameter)
  const CGRect stud = CGRectInset(outer, radius * 0.27, radius * 0.27);
  // Subtle lower shadow under the raised stud
  CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0 alpha:0.32].CGColor);
  CGContextFillEllipseInRect(ctx, CGRectOffset(stud, 0, 1.8));

  // Raised stud fill (slightly brighter plastic face)
  CGContextSaveGState(ctx);
  CGContextAddEllipseInRect(ctx, stud);
  CGContextClip(ctx);
  NSArray* studColors = @[(__bridge id)topColor.CGColor, (__bridge id)bottomColor.CGColor];
  CGGradientRef studGrad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)studColors, locs);
  CGContextDrawLinearGradient(ctx, studGrad, CGPointMake(center.x, CGRectGetMinY(stud)),
                              CGPointMake(center.x, CGRectGetMaxY(stud)), 0);
  CGGradientRelease(studGrad);

  // Top glossy specular crescent highlight
  const CGRect gloss = CGRectMake(CGRectGetMinX(stud) + CGRectGetWidth(stud) * 0.14,
                                  CGRectGetMinY(stud) + CGRectGetHeight(stud) * 0.06,
                                  CGRectGetWidth(stud) * 0.72, CGRectGetHeight(stud) * 0.36);
  CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:(pressed ? 0.45 : 0.30)].CGColor);
  CGContextFillEllipseInRect(ctx, gloss);
  CGContextRestoreGState(ctx);

  // Stud inner bevel outline
  CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.48].CGColor);
  CGContextSetLineWidth(ctx, 1.1);
  CGContextStrokeEllipseInRect(ctx, stud);

  CGColorSpaceRelease(cs);
}

void DrawMiniStud(CGContextRef ctx, CGPoint center, CGFloat r, CGFloat alpha) {
  const CGRect s = CGRectMake(center.x - r, center.y - r, r * 2.0, r * 2.0);
  CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0 alpha:alpha * 0.55].CGColor);
  CGContextFillEllipseInRect(ctx, CGRectOffset(s, 0, 0.8));
  CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:alpha * 0.18].CGColor);
  CGContextFillEllipseInRect(ctx, s);
  CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:alpha * 0.32].CGColor);
  CGContextSetLineWidth(ctx, 0.8);
  CGContextStrokeEllipseInRect(ctx, s);
}

}  // namespace

typedef NS_ENUM(NSInteger, LegoButtonStyle) {
  LegoButtonStyleStud = 0,   // Glossy round LEGO stud (A, B, X, Y)
  LegoButtonStyleArrow = 1,  // Glossy LEGO brick tile with chunky LEGO arrow (D-Pad)
  LegoButtonStyleBrick = 2,  // Glossy 2x1 LEGO brick (LB, RB, LT, RT, L3, R3, View, Menu)
};

@interface LegoButton : UIButton
@property(nonatomic) LegoButtonStyle legoStyle;
@property(nonatomic) NSInteger arrowDir;  // 0=Up, 1=Down, 2=Left, 3=Right
@property(nonatomic, strong) UIColor* legoTopColor;
@property(nonatomic, strong) UIColor* legoBottomColor;
@property(nonatomic, strong) UIColor* legoLabelColor;
@property(nonatomic, copy) NSString* legoLabel;
@property(nonatomic) BOOL legoPressed;
@property(nonatomic) BOOL legoEditing;
@end

@implementation LegoButton

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.contentMode = UIViewContentModeRedraw;
  }
  return self;
}

- (void)setLegoPressed:(BOOL)legoPressed {
  if (_legoPressed == legoPressed) {
    return;
  }
  _legoPressed = legoPressed;
  self.transform = legoPressed ? CGAffineTransformMakeScale(0.92, 0.92) : CGAffineTransformIdentity;
  [self setNeedsDisplay];
}

- (void)setLegoEditing:(BOOL)legoEditing {
  _legoEditing = legoEditing;
  [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  if (!ctx) {
    return;
  }

  if (self.legoStyle == LegoButtonStyleStud) {
    UIColor* top = self.legoTopColor ?: [UIColor colorWithWhite:0.35 alpha:0.82];
    UIColor* bot = self.legoBottomColor ?: [UIColor colorWithWhite:0.15 alpha:0.86];
    CGContextSaveGState(ctx);
    CGContextSetAlpha(ctx, self.legoPressed ? 1.0 : 0.84);
    DrawGlossyStud(ctx, rect, top, bot, self.legoPressed, self.legoEditing);
    CGContextRestoreGState(ctx);

    if (self.legoLabel.length > 0) {
      const CGFloat fontSize = std::max<CGFloat>(16.0, CGRectGetHeight(rect) * 0.42);
      UIFont* font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightHeavy];
      UIColor* fg = self.legoLabelColor ?: UIColor.whiteColor;
      NSShadow* shadow = [NSShadow new];
      shadow.shadowColor = (fg == UIColor.whiteColor) ? [UIColor colorWithWhite:0 alpha:0.75]
                                                      : [UIColor colorWithWhite:1 alpha:0.45];
      shadow.shadowOffset = CGSizeMake(0, 1.0);
      shadow.shadowBlurRadius = 1.5;
      NSDictionary* attrs = @{
        NSFontAttributeName : font,
        NSForegroundColorAttributeName : fg,
        NSShadowAttributeName : shadow,
      };
      const CGSize sz = [self.legoLabel sizeWithAttributes:attrs];
      const CGRect textRect = CGRectMake(CGRectGetMidX(rect) - sz.width * 0.5,
                                         CGRectGetMidY(rect) - sz.height * 0.5, sz.width, sz.height);
      [self.legoLabel drawInRect:textRect withAttributes:attrs];
    }
    return;
  }

  // LEGO Brick body (Arrow tile or 2x1 Brick)
  const CGRect body = CGRectInset(rect, 2.0, 2.0);
  const CGFloat corner = (self.legoStyle == LegoButtonStyleArrow) ? 9.0 : 10.0;
  UIBezierPath* brickPath = [UIBezierPath bezierPathWithRoundedRect:body cornerRadius:corner];

  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.legoPressed ? 0.98 : 0.80);

  // Brick base shadow
  UIBezierPath* shadowPath =
      [UIBezierPath bezierPathWithRoundedRect:CGRectOffset(body, 0, 1.5) cornerRadius:corner];
  [[UIColor colorWithWhite:0.0 alpha:0.55] setFill];
  [shadowPath fill];

  // Brick plastic gradient
  CGContextSaveGState(ctx);
  [brickPath addClip];
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  UIColor* topCol = self.legoPressed
                        ? [UIColor colorWithRed:0.35 green:0.38 blue:0.46 alpha:1.0]
                        : [UIColor colorWithRed:0.18 green:0.21 blue:0.27 alpha:1.0];
  UIColor* botCol = self.legoPressed
                        ? [UIColor colorWithRed:0.18 green:0.20 blue:0.26 alpha:1.0]
                        : [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:1.0];
  NSArray* colors = @[(__bridge id)topCol.CGColor, (__bridge id)botCol.CGColor];
  CGFloat locs[] = {0.0, 1.0};
  CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locs);
  CGContextDrawLinearGradient(ctx, grad, CGPointMake(CGRectGetMidX(body), CGRectGetMinY(body)),
                              CGPointMake(CGRectGetMidX(body), CGRectGetMaxY(body)), 0);
  CGGradientRelease(grad);
  CGColorSpaceRelease(cs);

  // Top plastic sheen bar
  [[UIColor colorWithWhite:1.0 alpha:0.14] setFill];
  CGContextFillRect(ctx, CGRectMake(CGRectGetMinX(body), CGRectGetMinY(body),
                                    CGRectGetWidth(body), CGRectGetHeight(body) * 0.34));
  CGContextRestoreGState(ctx);

  // Subtle embossed LEGO studs on the brick face
  if (self.legoStyle == LegoButtonStyleArrow) {
    const CGFloat pad = std::max<CGFloat>(7.0, CGRectGetWidth(body) * 0.19);
    const CGFloat studR = std::max<CGFloat>(2.4, CGRectGetWidth(body) * 0.068);
    DrawMiniStud(ctx, CGPointMake(CGRectGetMinX(body) + pad, CGRectGetMinY(body) + pad), studR, 0.9);
    DrawMiniStud(ctx, CGPointMake(CGRectGetMaxX(body) - pad, CGRectGetMinY(body) + pad), studR, 0.9);
    DrawMiniStud(ctx, CGPointMake(CGRectGetMinX(body) + pad, CGRectGetMaxY(body) - pad), studR, 0.9);
    DrawMiniStud(ctx, CGPointMake(CGRectGetMaxX(body) - pad, CGRectGetMaxY(body) - pad), studR, 0.9);
  } else {
    const CGFloat studR = std::min(CGRectGetHeight(body) * 0.24, CGRectGetWidth(body) * 0.16);
    const CGFloat dx = CGRectGetWidth(body) * 0.24;
    DrawMiniStud(ctx, CGPointMake(CGRectGetMidX(body) - dx, CGRectGetMidY(body)), studR, 0.75);
    DrawMiniStud(ctx, CGPointMake(CGRectGetMidX(body) + dx, CGRectGetMidY(body)), studR, 0.75);
  }

  // Brick beveled rim (LEGO yellow highlight when pressed or editing)
  UIColor* rimColor =
      (self.legoPressed || self.legoEditing)
          ? [UIColor colorWithRed:1.0 green:0.84 blue:0.12 alpha:0.95]
          : [UIColor colorWithWhite:1.0 alpha:0.30];
  [rimColor setStroke];
  brickPath.lineWidth = (self.legoPressed || self.legoEditing) ? 2.0 : 1.25;
  [brickPath stroke];

  if (self.legoStyle == LegoButtonStyleArrow) {
    // Draw chunky LEGO-style directional arrow in bright LEGO yellow
    const CGFloat cx = CGRectGetMidX(body);
    const CGFloat cy = CGRectGetMidY(body);
    const CGFloat s = std::min(CGRectGetWidth(body), CGRectGetHeight(body)) * 0.30;
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, cx, cy);
    CGFloat angle = 0.0;
    switch (self.arrowDir) {
      case 0: angle = 0.0; break;            // Up
      case 1: angle = M_PI; break;           // Down
      case 2: angle = -M_PI_2; break;        // Left
      case 3: angle = M_PI_2; break;         // Right
    }
    CGContextRotateCTM(ctx, angle);

    // Blocky LEGO arrow silhouette (pointed head + thick brick stem)
    CGMutablePathRef arrow = CGPathCreateMutable();
    CGPathMoveToPoint(arrow, nullptr, 0.0, -s * 1.05);
    CGPathAddLineToPoint(arrow, nullptr, s * 0.98, s * 0.08);
    CGPathAddLineToPoint(arrow, nullptr, s * 0.42, s * 0.08);
    CGPathAddLineToPoint(arrow, nullptr, s * 0.42, s * 0.92);
    CGPathAddLineToPoint(arrow, nullptr, -s * 0.42, s * 0.92);
    CGPathAddLineToPoint(arrow, nullptr, -s * 0.42, s * 0.08);
    CGPathAddLineToPoint(arrow, nullptr, -s * 0.98, s * 0.08);
    CGPathCloseSubpath(arrow);

    UIColor* arrowFill = self.legoPressed
                             ? UIColor.whiteColor
                             : [UIColor colorWithRed:1.0 green:0.84 blue:0.12 alpha:1.0];
    CGContextAddPath(ctx, arrow);
    CGContextSetFillColorWithColor(ctx, arrowFill.CGColor);
    CGContextFillPath(ctx);

    CGContextAddPath(ctx, arrow);
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:0.0 alpha:0.65].CGColor);
    CGContextSetLineWidth(ctx, 1.3);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGContextStrokePath(ctx);

    CGPathRelease(arrow);
    CGContextRestoreGState(ctx);
  } else if (self.legoLabel.length > 0) {
    const CGFloat fontSize = (self.legoLabel.length > 3) ? 12.5 : 14.0;
    UIFont* font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightBold];
    NSDictionary* attrs = @{
      NSFontAttributeName : font,
      NSForegroundColorAttributeName : UIColor.whiteColor,
    };
    const CGSize sz = [self.legoLabel sizeWithAttributes:attrs];
    const CGRect textRect = CGRectMake(CGRectGetMidX(body) - sz.width * 0.5,
                                       CGRectGetMidY(body) - sz.height * 0.5, sz.width, sz.height);
    [self.legoLabel drawInRect:textRect withAttributes:attrs];
  }

  CGContextRestoreGState(ctx);
}

@end

@interface LegoStudKnob : UIView
@end

@implementation LegoStudKnob
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;
  }
  return self;
}
- (void)drawRect:(CGRect)rect {
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  if (!ctx) {
    return;
  }
  UIColor* top = [UIColor colorWithRed:0.96 green:0.80 blue:0.16 alpha:0.90];
  UIColor* bot = [UIColor colorWithRed:0.78 green:0.56 blue:0.04 alpha:0.92];
  DrawGlossyStud(ctx, rect, top, bot, NO, NO);
}
@end

@interface GameStick : UIView
@property(nonatomic, copy) void (^movement)(CGPoint);
@property(nonatomic) BOOL editingLayout;
- (void)reset;
@end

@implementation GameStick {
  __weak UITouch* _finger;
  LegoStudKnob* _knob;
  CGPoint _vector;
}

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.42];
    self.layer.borderColor = [UIColor colorWithRed:1.0 green:0.84 blue:0.12 alpha:0.35].CGColor;
    self.layer.borderWidth = 1.5;
    self.clipsToBounds = NO;
    _knob = [LegoStudKnob new];
    [self addSubview:_knob];
    self.isAccessibilityElement = YES;
  }
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat diameter = CGRectGetWidth(self.bounds);
  self.layer.cornerRadius = diameter * 0.5;
  const CGFloat knobSize = diameter * 0.44;
  _knob.bounds = CGRectMake(0, 0, knobSize, knobSize);
  _knob.center = CGPointMake(CGRectGetMidX(self.bounds) + _vector.x * diameter * 0.28,
                             CGRectGetMidY(self.bounds) + _vector.y * diameter * 0.28);
  [_knob setNeedsDisplay];
}

- (void)moveFinger:(UITouch*)touch {
  CGPoint point = [touch locationInView:self];
  const CGFloat radius = std::max<CGFloat>(1, CGRectGetWidth(self.bounds) * 0.35);
  _vector = CGPointMake((point.x - CGRectGetMidX(self.bounds)) / radius,
                        (point.y - CGRectGetMidY(self.bounds)) / radius);
  const CGFloat length = std::hypot(_vector.x, _vector.y);
  if (length > 1) {
    _vector.x /= length;
    _vector.y /= length;
  }
  self.movement(_vector);
  [self setNeedsLayout];
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (!self.editingLayout && !_finger) {
    _finger = touches.anyObject;
    [self moveFinger:_finger];
  }
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (_finger && [touches containsObject:_finger]) {
    [self moveFinger:_finger];
  }
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (_finger && [touches containsObject:_finger]) {
    [self reset];
  }
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  [self touchesEnded:touches withEvent:event];
}

- (void)reset {
  _finger = nil;
  _vector = CGPointZero;
  self.movement(_vector);
  [self setNeedsLayout];
}
@end

@implementation GameOverlay {
  rex::gpu::IGraphicsSystem* _graphics;
  SDL_Joystick* _stick;
  SDL_JoystickID _virtualID;
  UIView* _controls;
  UILabel* _stats;
  UISegmentedControl* _displayMode;
  UILabel* _shaderBanner;
  Clock::time_point _lastShaderWork;
  UIView* _prebuildScreen;
  UILabel* _prebuildTitle;
  UILabel* _prebuildDetail;
  UIProgressView* _prebuildBar;
  Clock::time_point _prebuildStart;
  UIButton* _layoutButton;
  UIButton* _resetButton;
  UIButton* _settingsButton;
  UIView* _settingsPanel;
  UIPanGestureRecognizer* _layoutDrag;
  UIView* _draggedControl;
  BOOL _editingLayout;
  NSMutableDictionary<NSString*, NSArray<NSNumber*>*>* _savedPositions;
  GameStick* _move;
  GameStick* _aim;
  NSMutableDictionary<NSNumber*, LegoButton*>* _buttons;
  Clock::time_point _lastGamepadCheck;
  Clock::time_point _lastSample;
  double _lastCpu;
  uint64_t _lastGpu;
  NSInteger _displayModeIndex;  // 0=16:9 Fit, 1=True Wide (non-stretched), 2=Stretch
}

- (instancetype)initWithGraphics:(rex::gpu::IGraphicsSystem&)graphics {
  if ((self = [super initWithFrame:CGRectZero])) {
    _graphics = &graphics;
    __weak GameOverlay* weakOverlay = self;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundColor = UIColor.clearColor;

    _stats = [UILabel new];
    _stats.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
    _stats.textColor = [UIColor colorWithWhite:0.98 alpha:0.96];
    _stats.textAlignment = NSTextAlignmentCenter;
    _stats.numberOfLines = 5;
    _stats.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    _stats.layer.cornerRadius = 9;
    _stats.clipsToBounds = YES;
    _stats.hidden = [NSUserDefaults.standardUserDefaults boolForKey:kHideStatsPreference];

    _shaderBanner = [UILabel new];
    _shaderBanner.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
    _shaderBanner.textColor = [UIColor colorWithWhite:0.98 alpha:0.96];
    _shaderBanner.textAlignment = NSTextAlignmentCenter;
    _shaderBanner.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    _shaderBanner.layer.cornerRadius = 9;
    _shaderBanner.clipsToBounds = YES;
    _shaderBanner.userInteractionEnabled = NO;
    _shaderBanner.hidden = YES;
    [self addSubview:_shaderBanner];
    [self addSubview:_stats];

    _prebuildScreen = [UIView new];
    _prebuildScreen.backgroundColor = UIColor.blackColor;
    _prebuildScreen.userInteractionEnabled = NO;
    _prebuildScreen.hidden = YES;
    _prebuildTitle = [UILabel new];
    _prebuildTitle.text = legomarvel_lang::Tr(@"جاري تجهيز الشادرات", @"Preparing shaders");
    _prebuildTitle.textColor = [UIColor colorWithWhite:0.98 alpha:0.96];
    _prebuildTitle.textAlignment = NSTextAlignmentCenter;
    _prebuildTitle.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    _prebuildDetail = [UILabel new];
    _prebuildDetail.textColor = [UIColor colorWithWhite:0.75 alpha:0.96];
    _prebuildDetail.textAlignment = NSTextAlignmentCenter;
    _prebuildDetail.numberOfLines = 2;
    _prebuildDetail.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    _prebuildBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _prebuildBar.progressTintColor = [UIColor colorWithRed:1.0 green:0.84 blue:0.12 alpha:1.0];
    _prebuildBar.trackTintColor = [UIColor colorWithWhite:0.25 alpha:1];
    [_prebuildScreen addSubview:_prebuildTitle];
    [_prebuildScreen addSubview:_prebuildBar];
    [_prebuildScreen addSubview:_prebuildDetail];
    [self addSubview:_prebuildScreen];

    _controls = [UIView new];
    [self addSubview:_controls];

    _displayMode = [[UISegmentedControl alloc]
        initWithItems:@[
          @"16:9",
          legomarvel_lang::Tr(@"كامل", @"Wide"),
          legomarvel_lang::Tr(@"تمديد", @"Stretch")
        ]];
    _displayMode.accessibilityLabel = legomarvel_lang::Tr(@"وضع الشاشة", @"Display mode");
    _displayMode.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _displayMode.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
    _displayMode.selectedSegmentTintColor = [UIColor colorWithWhite:0.38 alpha:0.75];
    [_displayMode addTarget:self action:@selector(changeDisplayMode:)
           forControlEvents:UIControlEventValueChanged];
    [self addSubview:_displayMode];

    NSUserDefaults* preferences = NSUserDefaults.standardUserDefaults;
    _savedPositions = [[preferences dictionaryForKey:kTouchLayoutPreference] mutableCopy]
        ?: [NSMutableDictionary new];
    _displayModeIndex = [preferences objectForKey:kDisplayModePreference]
                            ? [preferences integerForKey:kDisplayModePreference]
                            : 1;  // Default: True Non-Stretched Fullscreen (HOR+)
    if (_displayModeIndex < 0 || _displayModeIndex > 2) {
      _displayModeIndex = 1;
    }
    [self applyDisplayMode];

    _buttons = [NSMutableDictionary new];

    // Authentic LEGO Marvel glossy round stud buttons for A, B, X, Y
    [self addStudButton:@"A"
                 action:SDL_GAMEPAD_BUTTON_SOUTH
               topColor:[UIColor colorWithRed:0.14 green:0.78 blue:0.36 alpha:1.0]
            bottomColor:[UIColor colorWithRed:0.05 green:0.46 blue:0.19 alpha:1.0]
             labelColor:UIColor.whiteColor];
    [self addStudButton:@"B"
                 action:SDL_GAMEPAD_BUTTON_EAST
               topColor:[UIColor colorWithRed:0.94 green:0.22 blue:0.22 alpha:1.0]
            bottomColor:[UIColor colorWithRed:0.62 green:0.08 blue:0.09 alpha:1.0]
             labelColor:UIColor.whiteColor];
    [self addStudButton:@"X"
                 action:SDL_GAMEPAD_BUTTON_WEST
               topColor:[UIColor colorWithRed:0.16 green:0.52 blue:0.98 alpha:1.0]
            bottomColor:[UIColor colorWithRed:0.06 green:0.26 blue:0.68 alpha:1.0]
             labelColor:UIColor.whiteColor];
    [self addStudButton:@"Y"
                 action:SDL_GAMEPAD_BUTTON_NORTH
               topColor:[UIColor colorWithRed:1.00 green:0.86 blue:0.16 alpha:1.0]
            bottomColor:[UIColor colorWithRed:0.82 green:0.58 blue:0.02 alpha:1.0]
             labelColor:[UIColor colorWithRed:0.10 green:0.10 blue:0.12 alpha:1.0]];

    // Authentic LEGO brick directional arrows for D-Pad (vector-drawn, zero Unicode issues)
    [self addArrowButton:@"Up" action:SDL_GAMEPAD_BUTTON_DPAD_UP dir:0];
    [self addArrowButton:@"Down" action:SDL_GAMEPAD_BUTTON_DPAD_DOWN dir:1];
    [self addArrowButton:@"Left" action:SDL_GAMEPAD_BUTTON_DPAD_LEFT dir:2];
    [self addArrowButton:@"Right" action:SDL_GAMEPAD_BUTTON_DPAD_RIGHT dir:3];

    // Glossy LEGO 2x1 brick buttons for shoulders, triggers, sticks, View & Menu
    [self addBrickButton:@"LB" action:SDL_GAMEPAD_BUTTON_LEFT_SHOULDER];
    [self addBrickButton:@"RB" action:SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER];
    [self addBrickButton:@"LT" action:kLeftTrigger];
    [self addBrickButton:@"RT" action:kRightTrigger];
    [self addBrickButton:@"L3" action:SDL_GAMEPAD_BUTTON_LEFT_STICK];
    [self addBrickButton:@"R3" action:SDL_GAMEPAD_BUTTON_RIGHT_STICK];
    [self addBrickButton:legomarvel_lang::Tr(@"خريطة", @"View") action:SDL_GAMEPAD_BUTTON_BACK];
    [self addBrickButton:legomarvel_lang::Tr(@"قائمة", @"Menu") action:SDL_GAMEPAD_BUTTON_START];

    _move = [GameStick new];
    _aim = [GameStick new];
    _move.tag = kMoveStick;
    _aim.tag = kLookStick;
    _move.accessibilityLabel = @"Move";
    _aim.accessibilityLabel = @"Look";
    [_controls addSubview:_move];
    [_controls addSubview:_aim];
    _layoutDrag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragControl:)];
    _layoutDrag.maximumNumberOfTouches = 1;
    _layoutDrag.enabled = NO;
    [_controls addGestureRecognizer:_layoutDrag];

    _layoutButton = [self toolbarButton:legomarvel_lang::Tr(@"ترتيب", @"Layout")
                                 action:@selector(toggleLayoutEditor)];
    _resetButton = [self toolbarButton:legomarvel_lang::Tr(@"إعادة", @"Reset")
                                action:@selector(resetLayout)];
    _resetButton.hidden = YES;
    _settingsButton = [self toolbarButton:nil action:@selector(openSettings)];
    _settingsButton.accessibilityLabel = @"Settings";
    _settingsButton.tintColor = UIColor.whiteColor;
    [_settingsButton setImage:[UIImage systemImageNamed:@"gearshape"] forState:UIControlStateNormal];
    _move.movement = ^(CGPoint value) { [weakOverlay moveStick:SDL_GAMEPAD_AXIS_LEFTX to:value]; };
    _aim.movement = ^(CGPoint value) { [weakOverlay moveStick:SDL_GAMEPAD_AXIS_RIGHTX to:value]; };
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(clearControls)
                                                name:UIApplicationWillResignActiveNotification
                                              object:nil];
    _lastCpu = -1.0;
    [self refresh];
  }
  return self;
}

- (LegoButton*)makeBaseButton:(NSString*)accessibility action:(NSInteger)action {
  LegoButton* button = [[LegoButton alloc] initWithFrame:CGRectZero];
  button.tag = action;
  button.accessibilityLabel = accessibility;
  [button addTarget:self action:@selector(pressed:) forControlEvents:UIControlEventTouchDown];
  [button addTarget:self action:@selector(released:)
      forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                       UIControlEventTouchCancel];
  _buttons[@(action)] = button;
  [_controls addSubview:button];
  return button;
}

- (void)addStudButton:(NSString*)title
               action:(NSInteger)action
             topColor:(UIColor*)top
          bottomColor:(UIColor*)bottom
           labelColor:(UIColor*)labelColor {
  LegoButton* button = [self makeBaseButton:title action:action];
  button.legoStyle = LegoButtonStyleStud;
  button.legoLabel = title;
  button.legoTopColor = top;
  button.legoBottomColor = bottom;
  button.legoLabelColor = labelColor;
}

- (void)addArrowButton:(NSString*)name action:(NSInteger)action dir:(NSInteger)dir {
  LegoButton* button = [self makeBaseButton:name action:action];
  button.legoStyle = LegoButtonStyleArrow;
  button.arrowDir = dir;
}

- (void)addBrickButton:(NSString*)title action:(NSInteger)action {
  LegoButton* button = [self makeBaseButton:title action:action];
  button.legoStyle = LegoButtonStyleBrick;
  button.legoLabel = title;
}

- (UIButton*)toolbarButton:(NSString*)title action:(SEL)action {
  UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
  [button setTitle:title forState:UIControlStateNormal];
  [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
  button.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
  button.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
  button.layer.cornerRadius = 9;
  if (action) {
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
  }
  [self addSubview:button];
  return button;
}

- (void)refreshLocalizedStrings {
  _prebuildTitle.text = legomarvel_lang::Tr(@"جاري تجهيز الشادرات", @"Preparing shaders");
  [_displayMode setTitle:@"16:9" forSegmentAtIndex:0];
  [_displayMode setTitle:legomarvel_lang::Tr(@"كامل", @"Wide") forSegmentAtIndex:1];
  [_displayMode setTitle:legomarvel_lang::Tr(@"تمديد", @"Stretch") forSegmentAtIndex:2];
  [_layoutButton setTitle:_editingLayout ? legomarvel_lang::Tr(@"تم", @"Done")
                                         : legomarvel_lang::Tr(@"ترتيب", @"Layout")
                 forState:UIControlStateNormal];
  [_resetButton setTitle:legomarvel_lang::Tr(@"إعادة", @"Reset") forState:UIControlStateNormal];
  LegoButton* backBtn = _buttons[@(SDL_GAMEPAD_BUTTON_BACK)];
  backBtn.legoLabel = legomarvel_lang::Tr(@"خريطة", @"View");
  [backBtn setNeedsDisplay];
  LegoButton* startBtn = _buttons[@(SDL_GAMEPAD_BUTTON_START)];
  startBtn.legoLabel = legomarvel_lang::Tr(@"قائمة", @"Menu");
  [startBtn setNeedsDisplay];
}

- (void)openSettings {
  if (_settingsPanel) {
    return;
  }
  [self clearControls];
  SDL_UpdateJoysticks();
  _controls.hidden = YES;
  __weak GameOverlay* weakOverlay = self;
  _settingsPanel = CreateGameSettingsPanel(
      !_stats.hidden,
      ^(BOOL visible) {
        GameOverlay* overlay = weakOverlay;
        if (overlay) {
          overlay->_stats.hidden = !visible;
          [NSUserDefaults.standardUserDefaults setBool:!visible forKey:kHideStatsPreference];
        }
      },
      ^{
        GameOverlay* overlay = weakOverlay;
        if (overlay) {
          [overlay refreshLocalizedStrings];
          [overlay->_settingsPanel removeFromSuperview];
          overlay->_settingsPanel = nil;
          [overlay openSettings];
        }
      },
      ^{ [weakOverlay closeSettings]; });
  _settingsPanel.frame = self.bounds;
  _settingsPanel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self addSubview:_settingsPanel];
}

- (void)closeSettings {
  [_settingsPanel removeFromSuperview];
  _settingsPanel = nil;
  [self updateTouchGamepad];
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
  UIView* result = [super hitTest:point withEvent:event];
  if (_editingLayout && [result isDescendantOfView:_controls]) {
    return _controls;
  }
  return result == self || result == _controls ? nil : result;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  _controls.frame = self.bounds;
  const CGRect safe = UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets);
  const CGFloat edge = std::clamp(CGRectGetWidth(safe) * 0.045, 20.0, 42.0);
  const CGFloat bottomInset = std::clamp(CGRectGetHeight(safe) * 0.05, 17.0, 35.0);
  const CGFloat left = CGRectGetMinX(safe) + edge;
  const CGFloat right = CGRectGetMaxX(safe) - edge;
  const CGFloat top = CGRectGetMinY(safe) + 8;
  const CGFloat bottom = CGRectGetMaxY(safe) - bottomInset;
  const CGFloat center = CGRectGetMidX(safe);
  const CGFloat scale = std::clamp(CGRectGetHeight(safe) / 380.0, 0.82, 1.13);
  const CGFloat stickSize = 106 * scale;
  const CGFloat key = std::max(46.0, 48 * scale);
  const CGFloat step = key + 5;
  const CGFloat gap = 12 * scale;
  const CGFloat toolbarRight = CGRectGetMaxX(safe) - 8;
  const CGFloat displayWidth = 174;
  const CGFloat displayX = toolbarRight - displayWidth;
  _stats.frame = CGRectMake(CGRectGetMinX(safe) + 8, top, 122, 88);
  _shaderBanner.frame = CGRectMake(CGRectGetMidX(safe) - 110, top, 220, 26);
  _prebuildScreen.frame = self.bounds;
  const CGFloat middle = CGRectGetMidY(self.bounds);
  const CGFloat barWidth = std::min<CGFloat>(360, CGRectGetWidth(safe) - 80);
  _prebuildTitle.frame = CGRectMake(CGRectGetMidX(safe) - 200, middle - 52, 400, 28);
  _prebuildBar.frame = CGRectMake(CGRectGetMidX(safe) - barWidth / 2, middle - 6, barWidth, 4);
  _prebuildDetail.frame = CGRectMake(CGRectGetMidX(safe) - 200, middle + 10, 400, 40);
  _displayMode.frame = CGRectMake(displayX, top, displayWidth, 44);
  _settingsButton.frame = CGRectMake(displayX - 52, top, 44, 44);
  _layoutButton.frame = CGRectMake(_editingLayout ? toolbarRight - 72 : displayX - 132, top, 72, 44);
  _resetButton.frame = CGRectMake(CGRectGetMinX(_layoutButton.frame) - 80, top, 72, 44);
  [self syncTrueFullscreenAspect];
  _move.frame = CGRectMake(left, bottom - stickSize, stickSize, stickSize);
  _aim.frame = CGRectMake(right - stickSize, bottom - stickSize, stickSize, stickSize);

  void (^place)(NSInteger, CGFloat, CGFloat, CGFloat, CGFloat) =
      ^(NSInteger action, CGFloat x, CGFloat y, CGFloat width, CGFloat height) {
        LegoButton* b = self->_buttons[@(action)];
        b.transform = CGAffineTransformIdentity;
        b.frame = CGRectMake(x - width / 2, y - height / 2, width, height);
        [b setNeedsDisplay];
      };
  const CGFloat buttonY = bottom - stickSize - step - key / 2 - gap;
  const CGFloat dpadX = left + step + key / 2;
  place(SDL_GAMEPAD_BUTTON_DPAD_UP, dpadX, buttonY - step, key, key);
  place(SDL_GAMEPAD_BUTTON_DPAD_DOWN, dpadX, buttonY + step, key, key);
  place(SDL_GAMEPAD_BUTTON_DPAD_LEFT, dpadX - step, buttonY, key, key);
  place(SDL_GAMEPAD_BUTTON_DPAD_RIGHT, dpadX + step, buttonY, key, key);

  const CGFloat actionX = right - step - key / 2;
  place(SDL_GAMEPAD_BUTTON_NORTH, actionX, buttonY - step, key, key);
  place(SDL_GAMEPAD_BUTTON_SOUTH, actionX, buttonY + step, key, key);
  place(SDL_GAMEPAD_BUTTON_WEST, actionX - step, buttonY, key, key);
  place(SDL_GAMEPAD_BUTTON_EAST, actionX + step, buttonY, key, key);
  place(SDL_GAMEPAD_BUTTON_LEFT_STICK, left + stickSize + gap + key / 2, bottom - key / 2, key, key);
  place(SDL_GAMEPAD_BUTTON_RIGHT_STICK, right - stickSize - gap - key / 2, bottom - key / 2, key, key);

  const CGFloat shoulderWidth = 56 * scale;
  const CGFloat shoulderOffset = step + key / 2 + gap + shoulderWidth / 2;
  const CGFloat shoulderRow = (key + 5) / 2;
  place(kLeftTrigger, dpadX + shoulderOffset, buttonY - shoulderRow, shoulderWidth, key * 0.88);
  place(SDL_GAMEPAD_BUTTON_LEFT_SHOULDER, dpadX + shoulderOffset, buttonY + shoulderRow, shoulderWidth, key * 0.88);
  place(kRightTrigger, actionX - shoulderOffset, buttonY - shoulderRow, shoulderWidth, key * 0.88);
  place(SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER, actionX - shoulderOffset, buttonY + shoulderRow, shoulderWidth, key * 0.88);
  place(SDL_GAMEPAD_BUTTON_BACK, center - 38, bottom - 22, 66, 40);
  place(SDL_GAMEPAD_BUTTON_START, center + 38, bottom - 22, 66, 40);

  const CGRect area = [self controlLayoutArea];
  if (CGRectIsEmpty(area)) {
    return;
  }
  for (UIView* control in _controls.subviews) {
    NSArray<NSNumber*>* position = _savedPositions[[self layoutKey:control]];
    if (position.count != 2) {
      continue;
    }
    const auto x = position[0].doubleValue;
    const auto y = position[1].doubleValue;
    if (std::isfinite(x) && std::isfinite(y)) {
      const CGPoint pt = CGPointMake(CGRectGetMinX(area) + x * CGRectGetWidth(area),
                                     CGRectGetMinY(area) + y * CGRectGetHeight(area));
      control.center = KeepControlInside(pt, control.bounds.size, area);
    }
  }
}

- (CGRect)controlLayoutArea {
  return UIEdgeInsetsInsetRect(self.bounds,
      UIEdgeInsets{self.safeAreaInsets.top + 56, self.safeAreaInsets.left + 8,
                   self.safeAreaInsets.bottom + 8, self.safeAreaInsets.right + 8});
}

- (NSString*)layoutKey:(UIView*)control {
  return [NSString stringWithFormat:@"%ld", static_cast<long>(control.tag)];
}

- (void)setEditingLayout:(BOOL)editing {
  [self clearControls];
  SDL_UpdateJoysticks();
  _editingLayout = editing;
  _move.editingLayout = editing;
  _aim.editingLayout = editing;
  _layoutDrag.enabled = editing;
  _draggedControl = nil;
  for (LegoButton* button in _buttons.allValues) {
    button.legoEditing = editing;
  }
  _move.layer.borderWidth = editing ? 2.5 : 1.5;
  _aim.layer.borderWidth = editing ? 2.5 : 1.5;
  [_layoutButton setTitle:editing ? legomarvel_lang::Tr(@"تم", @"Done")
                                  : legomarvel_lang::Tr(@"ترتيب", @"Layout")
                 forState:UIControlStateNormal];
  _resetButton.hidden = !editing;
  _displayMode.hidden = editing;
  _settingsButton.hidden = editing;
  [self setNeedsLayout];
}

- (void)toggleLayoutEditor {
  [self setEditingLayout:!_editingLayout];
}

- (void)resetLayout {
  [_savedPositions removeAllObjects];
  [NSUserDefaults.standardUserDefaults removeObjectForKey:kTouchLayoutPreference];
  [self setNeedsLayout];
}

- (void)dragControl:(UIPanGestureRecognizer*)drag {
  if (!_editingLayout) {
    return;
  }
  const CGRect area = [self controlLayoutArea];
  if (CGRectIsEmpty(area)) {
    return;
  }
  const auto state = drag.state;
  if (state == UIGestureRecognizerStateCancelled) {
    _draggedControl = nil;
    [self setNeedsLayout];
    return;
  }
  const CGPoint movement = [drag translationInView:_controls];
  if (state == UIGestureRecognizerStateBegan) {
    const CGPoint current = [drag locationInView:_controls];
    const CGPoint start = CGPointMake(current.x - movement.x, current.y - movement.y);
    for (UIView* control in _controls.subviews.reverseObjectEnumerator) {
      if (CGRectContainsPoint(control.frame, start)) {
        _draggedControl = control;
        [_controls bringSubviewToFront:control];
        break;
      }
    }
  }
  UIView* control = _draggedControl;
  if (!control) {
    return;
  }
  const CGPoint position = CGPointMake(control.center.x + movement.x, control.center.y + movement.y);
  control.center = KeepControlInside(position, control.bounds.size, area);
  [drag setTranslation:CGPointZero inView:_controls];
  if (state == UIGestureRecognizerStateEnded) {
    const double x = (control.center.x - CGRectGetMinX(area)) / CGRectGetWidth(area);
    const double y = (control.center.y - CGRectGetMinY(area)) / CGRectGetHeight(area);
    _savedPositions[[self layoutKey:control]] = @[@(x), @(y)];
    [NSUserDefaults.standardUserDefaults setObject:_savedPositions forKey:kTouchLayoutPreference];
    _draggedControl = nil;
  }
}

- (BOOL)setFillDisplay:(BOOL)fill {
  if (const auto setFill = MetalFunction<bool (*)(bool)>("RexMetalSetFillDisplay")) {
    return setFill(fill);
  }
  auto& settings = rex::GetSettingsRegistry();
  if (!settings.SetText(kLetterboxSetting, fill ? "false" : "true")) {
    return NO;
  }
  const auto setting = settings.Find(kLetterboxSetting);
  return setting && (*setting)->GetText() == (fill ? "false" : "true");
}

- (BOOL)updatePrebuildScreen:(Clock::time_point)now {
  const auto progress = MetalFunction<bool (*)(uint64_t*, uint64_t*)>("RexMetalShaderPrebuildProgress");
  uint64_t done = 0, total = 0;
  if (!progress || !progress(&done, &total)) {
    _prebuildScreen.hidden = YES;
    return NO;
  }
  if (_prebuildScreen.hidden) {
    _prebuildStart = now;
    _prebuildScreen.hidden = NO;
    [self bringSubviewToFront:_prebuildScreen];
  }
  const double seconds = std::chrono::duration<double>(now - _prebuildStart).count();
  _prebuildBar.progress = total ? float(double(done) / double(total)) : 0;
  const BOOL ar = legomarvel_lang::IsArabic();
  _prebuildDetail.text =
      total ? (ar ? [NSString stringWithFormat:@"%llu من %llu | %.0f ث\nأول تشغيل فقط يأخذ وقت",
                                               done, total, seconds]
                  : [NSString stringWithFormat:@"%llu of %llu | %.0f s\nOnly the first launch takes long",
                                               done, total, seconds])
            : (ar ? [NSString stringWithFormat:@"جاري قراءة الشادرات | %.0f ث", seconds]
                  : [NSString stringWithFormat:@"Reading the shader store | %.0f s", seconds]);
  return YES;
}

- (void)updateShaderBanner:(Clock::time_point)now {
  const auto backlog = MetalFunction<uint64_t (*)()>("RexMetalShaderBacklog");
  const uint64_t waiting = backlog ? backlog() : 0;
  if (waiting) {
    _lastShaderWork = now;
    _shaderBanner.text =
        legomarvel_lang::IsArabic()
            ? [NSString stringWithFormat:@"بناء الشادرات | %llu", waiting]
            : [NSString stringWithFormat:@"Building shaders | %llu", waiting];
    _shaderBanner.hidden = NO;
  } else if (!_shaderBanner.hidden && now - _lastShaderWork > 700ms) {
    _shaderBanner.hidden = YES;
  }
}

- (float)currentScreenAspect {
  CGRect b = self.bounds;
  if (CGRectGetWidth(b) <= 0 || CGRectGetHeight(b) <= 0) {
    b = UIScreen.mainScreen.bounds;
  }
  const CGFloat w = std::max(CGRectGetWidth(b), CGRectGetHeight(b));
  const CGFloat h = std::max<CGFloat>(1.0, std::min(CGRectGetWidth(b), CGRectGetHeight(b)));
  return static_cast<float>(w / h);
}

- (void)syncTrueFullscreenAspect {
  const bool trueWide = (_displayModeIndex == 1);
  LegoMarvelSetTrueFullscreen(trueWide, [self currentScreenAspect]);
}

- (void)applyDisplayMode {
  const BOOL fill = (_displayModeIndex == 1 || _displayModeIndex == 2);
  [self setFillDisplay:fill];
  [self syncTrueFullscreenAspect];
  _displayMode.enabled = YES;
  _displayMode.selectedSegmentIndex = _displayModeIndex;
}

- (void)changeDisplayMode:(UISegmentedControl*)control {
  _displayModeIndex = std::clamp<NSInteger>(control.selectedSegmentIndex, 0, 2);
  [NSUserDefaults.standardUserDefaults setInteger:_displayModeIndex forKey:kDisplayModePreference];
  [self applyDisplayMode];
}

- (void)moveStick:(int)axis to:(CGPoint)value {
  if (!_stick) {
    return;
  }
  SDL_SetJoystickVirtualAxis(_stick, axis, static_cast<Sint16>(value.x * SDL_JOYSTICK_AXIS_MAX));
  SDL_SetJoystickVirtualAxis(_stick, axis + 1, static_cast<Sint16>(value.y * SDL_JOYSTICK_AXIS_MAX));
}

- (void)setAction:(NSInteger)action pressed:(BOOL)pressed {
  if (!_stick) {
    return;
  }
  if (action == kLeftTrigger || action == kRightTrigger) {
    const auto axis =
        action == kLeftTrigger ? SDL_GAMEPAD_AXIS_LEFT_TRIGGER : SDL_GAMEPAD_AXIS_RIGHT_TRIGGER;
    SDL_SetJoystickVirtualAxis(_stick, axis, pressed ? SDL_JOYSTICK_AXIS_MAX : SDL_JOYSTICK_AXIS_MIN);
  } else {
    SDL_SetJoystickVirtualButton(_stick, static_cast<int>(action), pressed);
  }
}

- (void)pressed:(LegoButton*)button {
  if (_editingLayout) {
    return;
  }
  button.legoPressed = YES;
  [self setAction:button.tag pressed:YES];
}

- (void)released:(LegoButton*)button {
  button.legoPressed = NO;
  [self setAction:button.tag pressed:NO];
}

- (void)clearControls {
  [_move reset];
  [_aim reset];
  for (LegoButton* button in _buttons.allValues) {
    [self released:button];
  }
}

- (void)connectTouchGamepad {
  SDL_VirtualJoystickDesc description;
  SDL_INIT_INTERFACE(&description);
  description.type = SDL_JOYSTICK_TYPE_GAMEPAD;
  description.naxes = SDL_GAMEPAD_AXIS_COUNT;
  description.nbuttons = SDL_GAMEPAD_BUTTON_COUNT;
  description.name = "LEGO Marvel Touch Gamepad";
  _virtualID = SDL_AttachVirtualJoystick(&description);
  if (_virtualID) {
    _stick = SDL_OpenJoystick(_virtualID);
  }
  if (!_stick) {
    NSLog(@"Could not open the touch gamepad: %s", SDL_GetError());
    [self disconnectTouchGamepad];
    return;
  }
  [self clearControls];
  SDL_UpdateJoysticks();
  NSLog(@"LEGO Marvel touch gamepad connected");
}

- (void)disconnectTouchGamepad {
  [self clearControls];
  if (_stick) {
    SDL_CloseJoystick(_stick);
    _stick = nullptr;
  }
  if (_virtualID) {
    SDL_DetachVirtualJoystick(_virtualID);
    _virtualID = 0;
  }
}

- (void)updateTouchGamepad {
  int count = 0;
  SDL_JoystickID* gamepads = SDL_GetGamepads(&count);
  if (!gamepads) {
    _controls.hidden = !_stick || _settingsPanel != nil;
    _layoutButton.hidden = !_stick;
    return;
  }
  bool physical = false;
  for (int i = 0; i < count; ++i) {
    if (!SDL_IsJoystickVirtual(gamepads[i])) {
      physical = true;
      break;
    }
  }
  SDL_free(gamepads);
  if (physical && _stick) {
    if (_editingLayout) {
      [self setEditingLayout:NO];
    }
    [self disconnectTouchGamepad];
  } else if (!physical && !_stick) {
    [self connectTouchGamepad];
  }
  _layoutButton.hidden = physical || !_stick;
  _controls.hidden = _layoutButton.hidden || _settingsPanel != nil;
}

- (void)refresh {
  const auto now = Clock::now();
  if (now - _lastGamepadCheck >= 100ms) {
    [self updateTouchGamepad];
    if ([self updatePrebuildScreen:now]) {
      _shaderBanner.hidden = YES;
    } else {
      [self updateShaderBanner:now];
    }
    _lastGamepadCheck = now;
  }
  if (now - _lastSample < 500ms) {
    return;
  }
  const double cpu = CpuSeconds();
  const auto metalBusy = MetalFunction<uint64_t (*)()>("RexMetalGpuBusyNanoseconds");
  const uint64_t gpu = metalBusy ? metalBusy() : ReXGpuBusyNanoseconds();
  const double seconds = std::chrono::duration<double>(now - _lastSample).count();
  NSProcessInfo* process = NSProcessInfo.processInfo;
  const auto cores = std::max<NSUInteger>(1, process.activeProcessorCount);
  const double cpuPercent = _lastCpu < 0 || cpu < _lastCpu ? -1 : (cpu - _lastCpu) * 100 / (seconds * cores);
  const double gpuPercent = _lastGpu == 0 || gpu < _lastGpu ? -1 : (gpu - _lastGpu) / (seconds * 1e7);
  const double memory = MemoryMiB();
  const auto frame = _graphics->GetFrameStats();
  NSString* ram = memory < 0 ? @"--" : [NSString stringWithFormat:@"%.2f GB", memory / 1024];
  _stats.text =
      legomarvel_lang::IsArabic()
          ? [NSString stringWithFormat:@"فريم %5.1f\nمعالج %@\nكرت %@\nرام %@\nحرارة %@", frame.fps,
                                       Percentage(cpuPercent), Percentage(gpuPercent), ram,
                                       ThermalLabel(process.thermalState)]
          : [NSString stringWithFormat:@"FPS %5.1f\nCPU %@\nGPU %@\nRAM %@\nHEAT %@", frame.fps,
                                       Percentage(cpuPercent), Percentage(gpuPercent), ram,
                                       ThermalLabel(process.thermalState)];
  _lastSample = now;
  _lastCpu = cpu;
  _lastGpu = gpu;
}

- (void)disconnect {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [self disconnectTouchGamepad];
  [self removeFromSuperview];
}
@end
