#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Posted on the main thread whenever the typing language changes (hotkey, smart switch, menu, settings).
extern NSNotificationName const NevikeyLanguageDidChangeNotification;
/// Posted on the main thread whenever the event tap running state changes.
extern NSNotificationName const NevikeyRunningDidChangeNotification;
/// Posted on the main thread when macOS Secure Input transitions on/off.
extern NSNotificationName const NevikeySecureInputDidChangeNotification;

@interface NevikeyCore : NSObject

+ (BOOL)isAccessibilityTrusted;
+ (void)requestAccessibility;

+ (BOOL)start;
+ (void)stop;
+ (BOOL)isRunning;
+ (void)reenableEventTap;

/// 1 = Vietnamese, 0 = English.
+ (int)language;
+ (void)setLanguageByUser:(int)language;

/// Re-reads settings from UserDefaults into the engine after UI changes.
+ (void)reloadSettings;

+ (BOOL)frontAppIsExcluded;
+ (BOOL)isOtherInputLanguage;
+ (NSString *)frontAppName;
+ (NSString *)frontAppIdentifier;
+ (BOOL)frontAppMatchesIdentifier:(NSString *)identifier;
+ (NSArray<NSDictionary<NSString *, NSString *> *> *)runningWineApps;
+ (NSArray<NSDictionary<NSString *, NSString *> *> *)runningRawExecutableApps;
+ (nullable NSDictionary<NSString *, NSString *> *)resolveRunningApp:(NSRunningApplication *)app;
+ (nullable NSString *)extractWineExeFromProcArgsBuffer:(const void *)bytes length:(size_t)size;
+ (nullable NSString *)resolveMacPathForWineExe:(NSString *)wineExe;
+ (nullable NSString *)resolveHostBundleIdentifierForPath:(NSString *)path
                                            resolvedPath:(NSString *_Nullable *_Nullable)outHostPath;
+ (nullable NSString *)steamGameNameForPath:(NSString *)path;
+ (nullable NSImage *)iconForExecutablePath:(nullable NSString *)exePath
                                hostAppPath:(nullable NSString *)hostAppPath;
+ (NSString *)canonicalPathForPath:(nullable NSString *)path;
+ (void)clearAppCaches;

+ (void)frontmostAppChanged;
+ (void)applicationDidTerminate:(nullable NSRunningApplication *)app;
+ (void)activeSpaceChanged;

/// Maps non-QWERTY key events back to their QWERTY position when layout compat is active.
+ (int)hotkeyKeyCodeForEvent:(NSEvent *)event;
+ (void)setRecordingHotkey:(BOOL)recording;
+ (void)resetTyping;

@end

NS_ASSUME_NONNULL_END
