// Private CoreGraphics API, as DeskPad, yabai and others declare it. There is no public API for a virtual screen,
// nor for whether a window is minimized and which desktop (Space) it is on, nor for a Space above all others.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(CGFloat)refreshRate;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue;
@property(retain) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, vendorID, productID, serialNum;
@property CGSize sizeInMillimeters;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(retain) NSArray<CGVirtualDisplayMode *> *modes;
@property unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
@property(readonly) CGDirectDisplayID displayID;
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

int CGSMainConnectionID(void);
CGError CGSGetWindowTags(int connection, CGWindowID window, uint64_t *_Nonnull tags, int bits);
CFArrayRef _Nullable CGSCopyManagedDisplaySpaces(int connection) CF_RETURNS_RETAINED;
uint64_t CGSManagedDisplayGetCurrentSpace(int connection, CFStringRef _Nonnull display);
uint64_t CGSSpaceCreate(int connection, int flag, CFDictionaryRef _Nullable options);
void CGSSpaceSetAbsoluteLevel(int connection, uint64_t space, int level);
void CGSShowSpaces(int connection, CFArrayRef _Nonnull spaces);
void CGSAddWindowsToSpaces(int connection, CFArrayRef _Nonnull windows, CFArrayRef _Nonnull spaces);
CFArrayRef _Nullable CGSCopySpacesForWindows(int connection, int mask, CFArrayRef _Nonnull windows) CF_RETURNS_RETAINED;
