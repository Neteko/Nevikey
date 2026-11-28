#pragma once

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

namespace NevikeyAppContext {

struct FrontAppState {
    NSString* bundleId = @"UnknownApp";
    NSString* displayName = @"UnknownApp";
    NSString* _Nullable path = nil;
    NSString* _Nullable wineExe = nil;
    NSString* _Nullable bottlePath = nil;
    NSString* _Nullable hostAppPath = nil;
    bool isWine = false;
    pid_t pid = 0;
    bool excluded = false;
    bool isBrowser = false;
};

FrontAppState& CurrentState();

bool IsSupportedBrowserBundle(NSString* _Nullable bundleId);
bool IsIgnoredFrontApp(NSRunningApplication* _Nullable front);
void QueryFrontMostApp();
bool ClearFrontAppIfDead();
bool HasSmartSwitchContext();
NSString* FrontAppDisplayName();

void UpdateExclusionSet(NSArray* _Nullable rawItems);
void UpdateFrontExcluded();
bool FrontAppMatchesIdentifier(NSString* _Nullable identifier);

void ClearAppCaches();
NSString* CanonicalPath(NSString* _Nullable path);
NSString* _Nullable GetProcessCWD(pid_t pid);
NSString* _Nullable ExtractWineExeFromProcArgsBuffer(const void* _Nullable rawBytes, size_t size);
NSString* _Nullable ExtractBottlePrefixFromProcArgsBuffer(const void* _Nullable rawBytes, size_t size);
NSString* _Nullable ResolveMacPathFromWineExe(NSString* _Nullable wineExe,
                                              NSString* _Nullable bottlePrefix,
                                              NSString* _Nullable cwd,
                                              NSString* _Nullable execPath = nil);
BOOL AppBundleContainsWine(NSString* _Nullable path);
NSString* _Nullable ResolveHostAppBundlePath(NSString* _Nullable path,
                                             NSString* _Nullable* _Nullable outBundleID);
NSString* _Nullable SteamGameNameForPath(NSString* _Nullable path);
BOOL ProcessNameMatchesTruncated(NSString* _Nullable lhs, NSString* _Nullable rhs);
NSData* _Nullable ExtractICODataFromPEData(NSData* _Nullable peData);
NSImage* _Nullable IconForExecutablePath(NSString* _Nullable exePath, NSString* _Nullable hostAppPath);

NSDictionary<NSString*, NSString*>* _Nullable ResolveRunningApp(NSRunningApplication* _Nullable app);
NSArray<NSDictionary<NSString*, NSString*>*>* RunningWineApps();
NSArray<NSDictionary<NSString*, NSString*>*>* RunningRawExecutableApps();

// Exposed for unit testing Wine & Excluded path matching
NSSet<NSString*>* ExpandExcludedPathsFromSet(NSSet<NSString*>* items);
bool FrontAppMatchesExcluded(NSSet<NSString*>* excludedSet,
                             NSSet<NSString*>* excludedPaths,
                             NSString* _Nullable cwdOverride = nil);
bool WineMatchesExcludedPaths(pid_t pid,
                              NSString* _Nullable cwd,
                              NSSet<NSString*>* excludedPaths);

} // namespace NevikeyAppContext

NS_ASSUME_NONNULL_END
