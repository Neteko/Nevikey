#import "AppContext.h"
#import <ApplicationServices/ApplicationServices.h>
#import <algorithm>
#import <cstdint>
#import <cstring>
#import <errno.h>
#import <libproc.h>
#import <mutex>
#import <signal.h>
#import <sys/proc.h>
#import <sys/proc_info.h>
#import <sys/sysctl.h>
#import <unistd.h>
#import <vector>

namespace NevikeyAppContext {

static NSSet<NSString*>* _excludedApps = nil;
static NSSet<NSString*>* _excludedPaths = nil;

FrontAppState& CurrentState() {
    static FrontAppState state;
    return state;
}

// MARK: - Thread-Safe Caches

static std::mutex& CacheMutex() {
    static std::mutex mutex;
    return mutex;
}

struct CachedProcSnapshot {
    pid_t pid = 0;
    uint64_t startSec = 0;
    uint64_t startUsec = 0;
    NSString* _Nullable execPath = nil;
    NSString* _Nullable procName = nil;
    NSString* _Nullable wineExe = nil;
    NSString* _Nullable bottlePrefix = nil;
};

static NSMutableDictionary<NSString*, NSNumber*>* BundleWineProbeCache() {
    static NSMutableDictionary<NSString*, NSNumber*>* cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [NSMutableDictionary dictionary]; });
    return cache;
}

static NSMutableDictionary<NSString*, id>* ExecutableIconCache() {
    static NSMutableDictionary<NSString*, id>* cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [NSMutableDictionary dictionary]; });
    return cache;
}

static std::vector<CachedProcSnapshot>& ProcessSnapshotCache() {
    static std::vector<CachedProcSnapshot> vec;
    return vec;
}

void ClearAppCaches() {
    std::lock_guard<std::mutex> lock(CacheMutex());
    [BundleWineProbeCache() removeAllObjects];
    [ExecutableIconCache() removeAllObjects];
    ProcessSnapshotCache().clear();
}

// MARK: - Policy Sets

bool IsSupportedBrowserBundle(NSString* bundleId) {
    if (bundleId.length == 0) return false;
    static NSSet<NSString*>* browsers = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        browsers = [NSSet setWithArray:@[
            @"com.google.Chrome",
            @"com.google.Chrome.beta",
            @"com.google.Chrome.canary",
            @"com.brave.Browser",
            @"com.microsoft.edgemac",
            @"company.thebrowser.Browser",
            @"com.vivaldi.Vivaldi",
            @"org.chromium.Chromium",
            @"com.operasoftware.Opera",
            @"com.apple.Safari",
            @"com.apple.SafariTechnologyPreview"
        ]];
    });
    return [browsers containsObject:bundleId];
}

static NSArray<NSString*>* WindowsCompatibilityHostBundleIDs() {
    static NSArray<NSString*>* ids = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ids = @[
            @"com.codeweavers.CrossOver",
            @"com.isaacmarovitz.Whisky",
            @"org.winehq.wine",
            @"org.winehq.wine-stable.wine",
            @"org.winehq.wine-devel.wine",
            @"org.winehq.wine-staging.wine",
        ];
    });
    return ids;
}

static bool IsMultiBottleHostBundleID(NSString* _Nullable bundleId) {
    if (bundleId.length == 0) return false;
    NSString* lower = bundleId.lowercaseString;
    for (NSString* hostId in WindowsCompatibilityHostBundleIDs()) {
        if ([lower isEqualToString:hostId.lowercaseString]) return true;
    }
    return [lower hasPrefix:@"com.codeweavers."] ||
           [lower hasPrefix:@"com.isaacmarovitz.whisky"] ||
           [lower hasPrefix:@"org.winehq."];
}

static bool IsSteamHostBundleID(NSString* _Nullable bundleId) {
    if (bundleId.length == 0) return false;
    NSString* lower = bundleId.lowercaseString;
    return [lower isEqualToString:@"com.valvesoftware.steam"] ||
           [lower isEqualToString:@"com.valvesoftware.steam.streamingclient"] ||
           [lower isEqualToString:@"com.valvesoftware.steam.helper"];
}

static NSString* SelfBundleID() {
    return [[NSBundle mainBundle] bundleIdentifier];
}

bool IsIgnoredFrontApp(NSRunningApplication* front) {
    if (front == nil || front.activationPolicy == NSApplicationActivationPolicyProhibited) return true;
    if (front.processIdentifier == getpid()) return true;
    NSString* bundleId = front.bundleIdentifier;
    if (bundleId.length > 0 && [bundleId isEqualToString:SelfBundleID()]) return true;
    if (bundleId.length > 0 && [bundleId hasPrefix:@"com.apple.inputmethod."]) return true;
    if (![bundleId isEqualToString:@"com.apple.finder"]) {
        NSString* path = front.bundleURL.path;
        if (([bundleId hasPrefix:@"com.apple."] && front.activationPolicy != NSApplicationActivationPolicyRegular) ||
            ([path hasPrefix:@"/System/Library/"] && ![path hasPrefix:@"/System/Library/CoreServices/Applications/"])) {
            return true;
        }
    }
    return false;
}

static NSSet<NSString*>* IgnoredWineHelperExes() {
    static NSSet<NSString*>* set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSSet setWithObjects:
            @"wine.exe", @"wine64.exe", @"explorer.exe", @"services.exe",
            @"start.exe", @"conhost.exe", @"winedevice.exe", @"plugplay.exe",
            @"svchost.exe", @"rpcss.exe", @"steam.exe", @"winemenubuilder.exe",
            @"wineboot.exe", @"winedbg.exe", @"tabtip.exe",
            @"zfgamebrowser.exe", @"cefprocess.exe", @"crashreportclient.exe",
            nil];
    });
    return set;
}

static bool IsIgnoredWineExeName(NSString* fileNameLower) {
    if (fileNameLower.length == 0) return true;
    if ([IgnoredWineHelperExes() containsObject:fileNameLower]) return true;
    return [fileNameLower hasPrefix:@"unitycrashhandler"] ||
           [fileNameLower hasPrefix:@"zfgamebrowser"] ||
           [fileNameLower hasPrefix:@"crashreport"] ||
           [fileNameLower hasPrefix:@"cefsharp"] ||
           [fileNameLower hasSuffix:@"crashhandler.exe"] ||
           [fileNameLower hasSuffix:@"crashhandler64.exe"];
}

// MARK: - Path Normalization & Canonicalization

static NSString* NormalizeWinePath(NSString* _Nullable path) {
    if (path.length == 0) return @"";
    NSString* s = [path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    while (s.length > 1 && [s hasSuffix:@"/"]) {
        s = [s substringToIndex:s.length - 1];
    }
    return s;
}

NSString* CanonicalPath(NSString* _Nullable path) {
    if (path.length == 0) return @"";
    NSString* norm = NormalizeWinePath(path);
    if (![norm hasPrefix:@"/"]) return norm;
    NSURL* url = [[NSURL fileURLWithPath:norm] URLByResolvingSymlinksInPath].standardizedURL;
    NSString* resolved = url.path;
    return resolved.length > 0 ? resolved : [norm stringByStandardizingPath];
}

static NSString* TrimQuotesAndWhitespace(NSString* s) {
    if (s.length == 0) return @"";
    NSString* trimmed = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableCharacterSet* quoteSet = [[NSCharacterSet whitespaceAndNewlineCharacterSet] mutableCopy];
    [quoteSet addCharactersInString:@"\"'"];
    return [trimmed stringByTrimmingCharactersInSet:quoteSet];
}

static NSString* _Nullable EnclosingAppBundlePath(NSString* _Nullable path) {
    if (path.length == 0) return nil;
    NSString* std = [[NSURL fileURLWithPath:path] standardizedURL].path;
    NSArray<NSString*>* comps = std.pathComponents;
    for (NSInteger i = static_cast<NSInteger>(comps.count) - 1; i >= 0; i--) {
        if ([comps[static_cast<NSUInteger>(i)].pathExtension.lowercaseString isEqualToString:@"app"]) {
            NSArray<NSString*>* sub = [comps subarrayWithRange:NSMakeRange(0, static_cast<NSUInteger>(i) + 1)];
            return [NSString pathWithComponents:sub];
        }
    }
    return nil;
}

// MARK: - Feature 3: AppBundleContainsWine (7 SoundSource internal Wine paths)

BOOL AppBundleContainsWine(NSString* _Nullable path) {
    NSString* appPath = EnclosingAppBundlePath(path);
    if (appPath.length == 0) return NO;
    NSString* cacheKey = appPath.lowercaseString;
    {
        std::lock_guard<std::mutex> lock(CacheMutex());
        NSNumber* cached = BundleWineProbeCache()[cacheKey];
        if (cached != nil) return cached.boolValue ? YES : NO;
    }

    static NSArray<NSString*>* relWinePaths = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        relWinePaths = @[
            @"Contents/SharedSupport/wine/bin/wine",
            @"Contents/SharedSupport/wine/bin/wine64",
            @"Contents/Resources/wine/bin/wine",
            @"Contents/Resources/wine/bin/wine64",
            @"Contents/SharedSupport/CrossOver/bin/wine",
            @"Contents/Frameworks/wswine.bundle/bin/wine",
            @"Contents/Frameworks/wswine.bundle/bin/wine64",
        ];
    });

    NSFileManager* fm = [NSFileManager defaultManager];
    BOOL found = NO;
    for (NSString* rel in relWinePaths) {
        NSString* candidate = [appPath stringByAppendingPathComponent:rel];
        if ([fm isExecutableFileAtPath:candidate]) {
            found = YES;
            break;
        }
    }

    {
        std::lock_guard<std::mutex> lock(CacheMutex());
        NSMutableDictionary* map = BundleWineProbeCache();
        if (map.count >= 512) [map removeAllObjects];
        map[cacheKey] = @(found);
    }
    return found;
}

// MARK: - Feature 5: Outer .app / iOS Wrapper/*.app / Nested Helper Back-Resolution + MAXCOMLEN

static bool IsWineWrapperBundlePath(NSString* appPath) {
    NSString* bid = [NSBundle bundleWithPath:appPath].bundleIdentifier;
    if (IsMultiBottleHostBundleID(bid)) return true;
    NSString* bidLower = bid.lowercaseString ?: @"";
    if ([bidLower hasPrefix:@"com.portingkit"] || [bidLower hasPrefix:@"com.wineskin"]) return true;
    return AppBundleContainsWine(appPath) ? true : false;
}

static NSString* _Nullable BundleIdentifierForAppBundle(NSString* appPath) {
    NSString* bid = [NSBundle bundleWithPath:appPath].bundleIdentifier;
    if (bid.length > 0) return bid;

    NSString* wrappedSymlink = [appPath stringByAppendingPathComponent:@"WrappedBundle"];
    bid = [NSBundle bundleWithPath:wrappedSymlink].bundleIdentifier;
    if (bid.length > 0) return bid;

    NSString* wrapperDir = [appPath stringByAppendingPathComponent:@"Wrapper"];
    NSArray<NSString*>* items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:wrapperDir error:nil];
    for (NSString* entry in items) {
        if ([entry.pathExtension.lowercaseString isEqualToString:@"app"]) {
            NSString* innerPath = [wrapperDir stringByAppendingPathComponent:entry];
            bid = [NSBundle bundleWithPath:innerPath].bundleIdentifier;
            if (bid.length > 0) return bid;
        }
    }
    return nil;
}

NSString* _Nullable ResolveHostAppBundlePath(NSString* _Nullable rawPath,
                                             NSString* _Nullable* _Nullable outBundleID) {
    if (outBundleID) *outBundleID = nil;
    if (rawPath.length == 0) return nil;

    NSString* std = [[NSURL fileURLWithPath:NormalizeWinePath(rawPath)] standardizedURL].path;
    if ([std.pathExtension.lowercaseString isEqualToString:@"exe"]) return nil;

    NSArray<NSString*>* comps = std.pathComponents;
    if (comps.count == 0) return nil;

    NSUInteger firstAppIdx = NSNotFound;
    for (NSUInteger i = 0; i < comps.count; i++) {
        if ([comps[i].pathExtension.lowercaseString isEqualToString:@"app"]) {
            firstAppIdx = i;
            break;
        }
    }
    if (firstAppIdx == NSNotFound) return nil;

    NSString* outerApp = [NSString pathWithComponents:[comps subarrayWithRange:NSMakeRange(0, firstAppIdx + 1)]];
    if (firstAppIdx == comps.count - 1) {
        if (outBundleID) *outBundleID = BundleIdentifierForAppBundle(outerApp);
        return outerApp;
    }

    NSString* next = comps[firstAppIdx + 1];
    if ([next.lowercaseString isEqualToString:@"wrapper"] &&
        firstAppIdx + 2 < comps.count &&
        [comps[firstAppIdx + 2].pathExtension.lowercaseString isEqualToString:@"app"]) {
        if (outBundleID) *outBundleID = BundleIdentifierForAppBundle(outerApp);
        return outerApp;
    }

    if ([next isEqualToString:@"Contents"]) {
        bool hasApplicationsSegment = false;
        bool hasHelperExtension = false;
        for (NSUInteger i = firstAppIdx + 2; i < comps.count; i++) {
            NSString* seg = comps[i];
            if ([seg isEqualToString:@"Applications"]) {
                hasApplicationsSegment = true;
                break;
            }
            NSString* ext = seg.pathExtension.lowercaseString;
            if ([ext isEqualToString:@"app"] || [ext isEqualToString:@"xpc"] || [ext isEqualToString:@"appex"]) {
                hasHelperExtension = true;
            }
        }

        if (hasApplicationsSegment) {
            NSString* lastApp = EnclosingAppBundlePath(std);
            if (lastApp.length > 0 && outBundleID) *outBundleID = BundleIdentifierForAppBundle(lastApp);
            return lastApp;
        }
        if (hasHelperExtension) {
            if (IsWineWrapperBundlePath(outerApp)) return nil;
            if (outBundleID) *outBundleID = BundleIdentifierForAppBundle(outerApp);
            return outerApp;
        }
        if (outBundleID) *outBundleID = BundleIdentifierForAppBundle(outerApp);
        return outerApp;
    }

    if (outBundleID) *outBundleID = BundleIdentifierForAppBundle(outerApp);
    return outerApp;
}

BOOL ProcessNameMatchesTruncated(NSString* _Nullable lhs, NSString* _Nullable rhs) {
    if (lhs.length == 0 || rhs.length == 0) return NO;
    NSString* al = lhs.lowercaseString;
    NSString* bl = rhs.lowercaseString;
    if ([al isEqualToString:bl]) return YES;
    constexpr NSUInteger kKernelCommLimit = MAXCOMLEN > 1 ? static_cast<NSUInteger>(MAXCOMLEN - 1) : 15;
    if (al.length == kKernelCommLimit && bl.length > kKernelCommLimit && [bl hasPrefix:al]) return YES;
    if (bl.length == kKernelCommLimit && al.length > kKernelCommLimit && [al hasPrefix:bl]) return YES;
    return NO;
}

// MARK: - Feature 4: Steam Raw Mach-O Detection & Anti-Collapse

NSString* _Nullable SteamGameNameForPath(NSString* _Nullable rawPath) {
    if (rawPath.length == 0) return nil;
    NSString* norm = NormalizeWinePath(rawPath);
    NSRange r = [norm rangeOfString:@"/steamapps/common/" options:NSCaseInsensitiveSearch];
    if (r.location == NSNotFound) return nil;
    NSUInteger start = NSMaxRange(r);
    if (start >= norm.length) return nil;
    NSString* tail = [norm substringFromIndex:start];
    NSUInteger slashIdx = [tail rangeOfString:@"/"].location;
    NSString* folder = (slashIdx == NSNotFound) ? tail : [tail substringToIndex:slashIdx];
    return folder.length > 0 ? folder : nil;
}

static bool IsIgnoredSteamHelperBinary(NSString* _Nullable execPath) {
    if (execPath.length == 0) return true;
    NSString* lower = execPath.lowercaseString;
    NSString* gameFolder = SteamGameNameForPath(execPath);
    if ([gameFolder.lowercaseString hasPrefix:@"steamworks"]) return true;
    NSString* base = lower.lastPathComponent;
    return [base containsString:@"crashhandler"] ||
           [base hasPrefix:@"cef"] ||
           [base containsString:@"breakpad"] ||
           [base isEqualToString:@"steam_osx"] ||
           [base isEqualToString:@"ipcserver"];
}

// MARK: - Feature 1: KERN_PROCARGS2 argv (.exe) + envp (WINEPREFIX / CX_BOTTLE) & dosdevices Mapping

static NSString* _Nullable NormalizeValidatedExeArg(NSString* rawArg) {
    NSString* cleaned = TrimQuotesAndWhitespace(rawArg);
    if (cleaned.length < 5) return nil;
    NSString* lower = cleaned.lowercaseString;
    if (![lower hasSuffix:@".exe"]) return nil;
    if ([cleaned hasPrefix:@"-"]) return nil;

    NSCharacterSet* pathSeparators = [NSCharacterSet characterSetWithCharactersInString:@"/\\:"];
    NSRange eqRange = [cleaned rangeOfString:@"="];
    if (eqRange.location != NSNotFound) {
        NSRange sepRange = [cleaned rangeOfCharacterFromSet:pathSeparators];
        if (sepRange.location == NSNotFound || eqRange.location < sepRange.location) {
            return nil;
        }
    }

    NSString* fileName = NormalizeWinePath(lower).lastPathComponent;
    if (IsIgnoredWineExeName(fileName)) return nil;
    return cleaned;
}

static void ParseProcArgsBuffer(const void* _Nullable rawBytes,
                                size_t size,
                                NSString* _Nullable* _Nullable outWineExe,
                                NSString* _Nullable* _Nullable outBottlePrefix) {
    if (outWineExe) *outWineExe = nil;
    if (outBottlePrefix) *outBottlePrefix = nil;
    if (!rawBytes || size < sizeof(int) + 2) return;

    const char* bytes = static_cast<const char*>(rawBytes);
    int argc = 0;
    memcpy(&argc, bytes, sizeof(int));
    if (argc < 0 || argc > 4096) return;

    size_t pos = sizeof(int);
    while (pos < size && bytes[pos] != '\0') pos++;
    while (pos < size && bytes[pos] == '\0') pos++;

    NSString* lastExe = nil;
    for (int i = 0; i < argc && pos < size; i++) {
        const char* arg = bytes + pos;
        size_t len = strnlen(arg, size - pos);
        pos += len;
        if (pos < size && bytes[pos] == '\0') pos++;
        if (len == 0) continue;

        NSString* nsArg = [[NSString alloc] initWithBytes:arg length:len encoding:NSUTF8StringEncoding];
        if (!nsArg) nsArg = [[NSString alloc] initWithBytes:arg length:len encoding:NSISOLatin1StringEncoding];
        if (!nsArg) continue;

        if (outWineExe) {
            NSString* candidate = NormalizeValidatedExeArg(nsArg);
            if (candidate.length > 0) lastExe = candidate;
        }
    }
    if (outWineExe) *outWineExe = lastExe;
    if (!outBottlePrefix) return;

    NSString* winePrefix = nil;
    NSString* cxBottlePath = nil;
    NSString* cxBottle = nil;

    while (pos < size) {
        if (bytes[pos] == '\0') {
            pos++;
            continue;
        }
        const char* env = bytes + pos;
        size_t len = strnlen(env, size - pos);
        pos += len;
        if (pos < size && bytes[pos] == '\0') pos++;
        if (len == 0) continue;

        NSString* nsEnv = [[NSString alloc] initWithBytes:env length:len encoding:NSUTF8StringEncoding];
        if (!nsEnv) nsEnv = [[NSString alloc] initWithBytes:env length:len encoding:NSISOLatin1StringEncoding];
        if (!nsEnv) continue;

        if (!winePrefix && [nsEnv hasPrefix:@"WINEPREFIX="]) {
            NSString* v = TrimQuotesAndWhitespace([nsEnv substringFromIndex:11]);
            if (v.length > 0) winePrefix = NormalizeWinePath(v);
        } else if (!cxBottlePath && [nsEnv hasPrefix:@"CX_BOTTLE_PATH="]) {
            NSString* v = TrimQuotesAndWhitespace([nsEnv substringFromIndex:15]);
            if (v.length > 0) cxBottlePath = NormalizeWinePath(v);
        } else if (!cxBottle && [nsEnv hasPrefix:@"CX_BOTTLE="]) {
            NSString* v = TrimQuotesAndWhitespace([nsEnv substringFromIndex:10]);
            if (v.length > 0) cxBottle = NormalizeWinePath(v);
        }
    }

    if (winePrefix.length > 0) {
        *outBottlePrefix = [winePrefix stringByStandardizingPath];
    } else if (cxBottle.length > 0) {
        if ([cxBottle hasPrefix:@"/"]) {
            *outBottlePrefix = [cxBottle stringByStandardizingPath];
        } else if (cxBottlePath.length > 0) {
            *outBottlePrefix = [[cxBottlePath stringByAppendingPathComponent:cxBottle] stringByStandardizingPath];
        }
    }
}

NSString* _Nullable ExtractWineExeFromProcArgsBuffer(const void* _Nullable rawBytes, size_t size) {
    NSString* wineExe = nil;
    ParseProcArgsBuffer(rawBytes, size, &wineExe, nullptr);
    return wineExe;
}

NSString* _Nullable ExtractBottlePrefixFromProcArgsBuffer(const void* _Nullable rawBytes, size_t size) {
    NSString* bottlePrefix = nil;
    ParseProcArgsBuffer(rawBytes, size, nullptr, &bottlePrefix);
    return bottlePrefix;
}

static NSArray<NSString*>* CandidateBottlePrefixes(NSString* _Nullable bottlePrefix,
                                                   NSString* _Nullable cwd,
                                                   NSString* _Nullable execPath) {
    NSMutableArray<NSString*>* prefixes = [NSMutableArray array];
    NSMutableSet<NSString*>* seen = [NSMutableSet set];
    NSFileManager* fm = [NSFileManager defaultManager];

    auto addPrefix = [&](NSString* _Nullable raw) {
        if (raw.length == 0) return;
        NSString* norm = NormalizeWinePath([raw stringByStandardizingPath]);
        if (norm.length == 0) return;
        NSString* key = norm.lowercaseString;
        if ([seen containsObject:key]) return;
        [seen addObject:key];
        [prefixes addObject:norm];
    };

    addPrefix(bottlePrefix);

    if (cwd.length > 0) {
        NSString* normCwd = NormalizeWinePath(cwd);
        for (NSString* marker in @[@"/drive_c", @"/dosdevices"]) {
            NSUInteger searchEnd = normCwd.length;
            while (searchEnd > 0) {
                NSRange r = [normCwd rangeOfString:marker
                                           options:(NSCaseInsensitiveSearch | NSBackwardsSearch)
                                             range:NSMakeRange(0, searchEnd)];
                if (r.location == NSNotFound) break;
                NSUInteger endIdx = NSMaxRange(r);
                if (endIdx == normCwd.length || [normCwd characterAtIndex:endIdx] == '/') {
                    addPrefix([normCwd substringToIndex:r.location]);
                    break;
                }
                searchEnd = r.location;
            }
        }
        BOOL isDir = NO;
        if (([fm fileExistsAtPath:[normCwd stringByAppendingPathComponent:@"drive_c"] isDirectory:&isDir] && isDir) ||
            ([fm fileExistsAtPath:[normCwd stringByAppendingPathComponent:@"dosdevices"] isDirectory:&isDir] && isDir)) {
            addPrefix(normCwd);
        }
    }

    NSString* enclosingApp = EnclosingAppBundlePath(execPath);
    if (enclosingApp.length > 0) {
        for (NSString* rel in @[@"Contents/SharedSupport/prefix", @"Contents/Resources/prefix", @"Contents/Resources"]) {
            NSString* cand = [enclosingApp stringByAppendingPathComponent:rel];
            BOOL isDir = NO;
            if (([fm fileExistsAtPath:[cand stringByAppendingPathComponent:@"dosdevices"] isDirectory:&isDir] && isDir) ||
                ([fm fileExistsAtPath:[cand stringByAppendingPathComponent:@"drive_c"] isDirectory:&isDir] && isDir)) {
                addPrefix(cand);
            }
        }
        BOOL isDir = NO;
        if (([fm fileExistsAtPath:[enclosingApp stringByAppendingPathComponent:@"dosdevices"] isDirectory:&isDir] && isDir) ||
            ([fm fileExistsAtPath:[enclosingApp stringByAppendingPathComponent:@"drive_c"] isDirectory:&isDir] && isDir)) {
            addPrefix(enclosingApp);
        }
    }

    addPrefix([NSHomeDirectory() stringByAppendingPathComponent:@".wine"]);
    return prefixes;
}

static NSString* _Nullable DeriveMacPathStringFromWineExe(NSString* _Nullable wineExe,
                                                         NSString* _Nullable bottlePrefix,
                                                         NSString* _Nullable cwd,
                                                         NSString* _Nullable execPath) {
    NSString* norm = NormalizeWinePath(TrimQuotesAndWhitespace(wineExe ?: @""));
    if (norm.length < 4) return nil;
    if ([norm hasPrefix:@"/"]) return norm;

    unichar rawDrive = [norm characterAtIndex:0];
    if (rawDrive >= 'A' && rawDrive <= 'Z') rawDrive = static_cast<unichar>(rawDrive + ('a' - 'A'));
    if (rawDrive < 'a' || rawDrive > 'z' || [norm characterAtIndex:1] != ':' || [norm characterAtIndex:2] != '/') {
        return nil;
    }

    NSString* rest = [norm substringFromIndex:2];
    NSFileManager* fm = [NSFileManager defaultManager];
    NSArray<NSString*>* prefixes = CandidateBottlePrefixes(bottlePrefix, cwd, execPath);

    for (NSString* prefix in prefixes) {
        NSString* driveLink = [NSString stringWithFormat:@"%@/dosdevices/%c:", prefix, static_cast<char>(rawDrive)];
        if ([fm fileExistsAtPath:driveLink]) {
            NSString* candidate = [driveLink stringByAppendingString:rest];
            if ([fm fileExistsAtPath:candidate]) {
                return CanonicalPath(candidate);
            }
        }
        if (rawDrive == 'c') {
            NSString* driveC = [NSString stringWithFormat:@"%@/drive_c%@", prefix, rest];
            if ([fm fileExistsAtPath:driveC]) {
                return CanonicalPath(driveC);
            }
        }
    }

    if (rawDrive == 'z') return rest;
    if (rawDrive == 'c') {
        for (NSString* prefix in prefixes) {
            NSString* driveC = [NSString stringWithFormat:@"%@/drive_c", prefix];
            BOOL isDir = NO;
            if ([fm fileExistsAtPath:driveC isDirectory:&isDir] && isDir) {
                return [driveC stringByAppendingString:rest];
            }
            if (bottlePrefix.length > 0 && [prefix isEqualToString:bottlePrefix]) {
                return [driveC stringByAppendingString:rest];
            }
        }
    } else if (prefixes.count > 0) {
        NSString* driveLink = [NSString stringWithFormat:@"%@/dosdevices/%c:", prefixes[0], static_cast<char>(rawDrive)];
        if ([fm fileExistsAtPath:driveLink]) {
            return CanonicalPath([driveLink stringByAppendingString:rest]);
        }
    }
    return nil;
}

NSString* _Nullable ResolveMacPathFromWineExe(NSString* _Nullable wineExe,
                                              NSString* _Nullable bottlePrefix,
                                              NSString* _Nullable cwd,
                                              NSString* _Nullable execPath) {
    NSString* candidate = DeriveMacPathStringFromWineExe(wineExe, bottlePrefix, cwd, execPath);
    if (candidate.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
        return CanonicalPath(candidate);
    }
    return nil;
}

// MARK: - Feature 2: Zero-Dependency mmap PE32/PE32+ .rsrc Icon Extractor

inline uint16_t ReadU16LE(const uint8_t* b, size_t off) {
    return static_cast<uint16_t>(b[off]) | (static_cast<uint16_t>(b[off + 1]) << 8);
}

inline uint32_t ReadU32LE(const uint8_t* b, size_t off) {
    return static_cast<uint32_t>(b[off]) |
           (static_cast<uint32_t>(b[off + 1]) << 8) |
           (static_cast<uint32_t>(b[off + 2]) << 16) |
           (static_cast<uint32_t>(b[off + 3]) << 24);
}

inline void AppendU16LE(NSMutableData* out, uint16_t val) {
    uint8_t buf[2] = { static_cast<uint8_t>(val & 0xFF), static_cast<uint8_t>((val >> 8) & 0xFF) };
    [out appendBytes:buf length:2];
}

inline void AppendU32LE(NSMutableData* out, uint32_t val) {
    uint8_t buf[4] = {
        static_cast<uint8_t>(val & 0xFF),
        static_cast<uint8_t>((val >> 8) & 0xFF),
        static_cast<uint8_t>((val >> 16) & 0xFF),
        static_cast<uint8_t>((val >> 24) & 0xFF),
    };
    [out appendBytes:buf length:4];
}

struct PESectionRange {
    uint32_t vaddr = 0;
    uint32_t vsize = 0;
    uint32_t rawPtr = 0;
    uint32_t rawSize = 0;
};

static bool RvaToFileOffset(uint32_t rva, const std::vector<PESectionRange>& sections, size_t fileLen, size_t& outOff) {
    for (const auto& s : sections) {
        uint64_t span = std::max<uint64_t>(s.vsize, s.rawSize);
        if (span == 0 || s.rawPtr == 0) continue;
        if (rva >= s.vaddr && static_cast<uint64_t>(rva) < static_cast<uint64_t>(s.vaddr) + span) {
            uint64_t off = static_cast<uint64_t>(s.rawPtr) + (rva - s.vaddr);
            if (off < fileLen) {
                outOff = static_cast<size_t>(off);
                return true;
            }
        }
    }
    return false;
}

static NSData* _Nullable ReadFirstResourceLeaf(const uint8_t* b,
                                               size_t len,
                                               size_t rsrcBase,
                                               uint32_t leafOrDirOffset,
                                               const std::vector<PESectionRange>& sections,
                                               int depth) {
    if (depth > 4) return nil;
    if ((leafOrDirOffset & 0x80000000U) == 0) {
        uint64_t dataEntryOff = static_cast<uint64_t>(rsrcBase) + leafOrDirOffset;
        if (dataEntryOff + 16ULL > len) return nil;
        uint32_t dataRVA = ReadU32LE(b, static_cast<size_t>(dataEntryOff));
        uint32_t dataSize = ReadU32LE(b, static_cast<size_t>(dataEntryOff) + 4);
        size_t fileOff = 0;
        if (dataSize == 0 || dataSize > 32U * 1024U * 1024U) return nil;
        if (!RvaToFileOffset(dataRVA, sections, len, fileOff)) return nil;
        if (static_cast<uint64_t>(fileOff) + dataSize > len) return nil;
        return [NSData dataWithBytes:b + fileOff length:dataSize];
    }

    uint64_t dirOff = static_cast<uint64_t>(rsrcBase) + (leafOrDirOffset & 0x7FFFFFFFU);
    if (dirOff + 16ULL > len) return nil;
    uint16_t named = ReadU16LE(b, static_cast<size_t>(dirOff) + 12);
    uint16_t ids = ReadU16LE(b, static_cast<size_t>(dirOff) + 14);
    uint64_t total = static_cast<uint64_t>(named) + ids;
    if (total == 0 || total > 4096ULL || dirOff + 16ULL + total * 8ULL > len) return nil;

    for (uint64_t i = 0; i < total; i++) {
        size_t entryOff = static_cast<size_t>(dirOff + 16ULL + i * 8ULL);
        uint32_t child = ReadU32LE(b, entryOff + 4);
        NSData* leaf = ReadFirstResourceLeaf(b, len, rsrcBase, child, sections, depth + 1);
        if (leaf.length > 0) return leaf;
    }
    return nil;
}

NSData* _Nullable ExtractICODataFromPEData(NSData* _Nullable peData) {
    if (!peData || peData.length < 64) return nil;
    const uint8_t* b = static_cast<const uint8_t*>(peData.bytes);
    size_t len = peData.length;
    if (!b || b[0] != 'M' || b[1] != 'Z') return nil;

    uint64_t peOff = ReadU32LE(b, 0x3C);
    if (peOff + 24ULL > len) return nil;
    if (b[peOff] != 'P' || b[peOff + 1] != 'E' || b[peOff + 2] != 0 || b[peOff + 3] != 0) return nil;

    size_t coff = static_cast<size_t>(peOff + 4);
    uint16_t numSections = ReadU16LE(b, coff + 2);
    uint16_t sizeOfOpt = ReadU16LE(b, coff + 16);
    if (numSections == 0 || numSections > 256 || sizeOfOpt < 96) return nil;

    uint64_t opt = static_cast<uint64_t>(coff) + 20ULL;
    if (opt + sizeOfOpt > len) return nil;

    uint16_t magic = ReadU16LE(b, static_cast<size_t>(opt));
    uint64_t numRvaOff = 0;
    uint64_t dataDirOff = 0;
    if (magic == 0x010B) {
        if (sizeOfOpt < 120) return nil;
        numRvaOff = opt + 92ULL;
        dataDirOff = opt + 96ULL;
    } else if (magic == 0x020B) {
        if (sizeOfOpt < 136) return nil;
        numRvaOff = opt + 108ULL;
        dataDirOff = opt + 112ULL;
    } else {
        return nil;
    }

    uint32_t numRvas = ReadU32LE(b, static_cast<size_t>(numRvaOff));
    if (numRvas <= 2 || dataDirOff + 24ULL > opt + sizeOfOpt) return nil;

    uint32_t rsrcRVA = ReadU32LE(b, static_cast<size_t>(dataDirOff + 16ULL));
    if (rsrcRVA == 0) return nil;

    uint64_t secTable = opt + sizeOfOpt;
    if (secTable + static_cast<uint64_t>(numSections) * 40ULL > len) return nil;

    std::vector<PESectionRange> sections;
    sections.reserve(numSections);
    for (uint16_t i = 0; i < numSections; i++) {
        size_t sh = static_cast<size_t>(secTable + static_cast<uint64_t>(i) * 40ULL);
        PESectionRange range;
        range.vsize = ReadU32LE(b, sh + 8);
        range.vaddr = ReadU32LE(b, sh + 12);
        range.rawSize = ReadU32LE(b, sh + 16);
        range.rawPtr = ReadU32LE(b, sh + 20);
        sections.push_back(range);
    }

    size_t rsrcBase = 0;
    if (!RvaToFileOffset(rsrcRVA, sections, len, rsrcBase)) return nil;
    if (rsrcBase + 16 > len) return nil;

    uint16_t rootNamed = ReadU16LE(b, rsrcBase + 12);
    uint16_t rootIds = ReadU16LE(b, rsrcBase + 14);
    uint64_t rootTotal = static_cast<uint64_t>(rootNamed) + rootIds;
    if (rootTotal == 0 || rootTotal > 4096ULL || rsrcBase + 16ULL + rootTotal * 8ULL > len) return nil;

    struct GroupCandidate {
        uint64_t sortKey;
        NSData* data;
    };
    std::vector<GroupCandidate> groupCandidates;
    NSMutableDictionary<NSNumber*, NSData*>* rtIcons = [NSMutableDictionary dictionary];

    for (uint64_t i = 0; i < rootTotal; i++) {
        size_t eOff = rsrcBase + 16 + static_cast<size_t>(i) * 8;
        uint32_t typeId = ReadU32LE(b, eOff);
        uint32_t subOff = ReadU32LE(b, eOff + 4);
        if ((typeId & 0x80000000U) != 0 || (subOff & 0x80000000U) == 0) continue;
        if (typeId != 3U && typeId != 14U) continue;

        uint64_t lvl2Dir = static_cast<uint64_t>(rsrcBase) + (subOff & 0x7FFFFFFFU);
        if (lvl2Dir + 16ULL > len) continue;
        uint16_t l2Named = ReadU16LE(b, static_cast<size_t>(lvl2Dir) + 12);
        uint16_t l2Ids = ReadU16LE(b, static_cast<size_t>(lvl2Dir) + 14);
        uint64_t l2Total = static_cast<uint64_t>(l2Named) + l2Ids;
        if (l2Total == 0 || l2Total > 4096ULL || lvl2Dir + 16ULL + l2Total * 8ULL > len) continue;

        for (uint64_t j = 0; j < l2Total; j++) {
            size_t itemOff = static_cast<size_t>(lvl2Dir + 16ULL + j * 8ULL);
            uint32_t nameOrId = ReadU32LE(b, itemOff);
            uint32_t langVal = ReadU32LE(b, itemOff + 4);
            NSData* leaf = ReadFirstResourceLeaf(b, len, rsrcBase, langVal, sections, 0);
            if (leaf.length == 0) continue;

            if (typeId == 14U) {
                bool isNamed = (nameOrId & 0x80000000U) != 0;
                uint64_t key = isNamed ? (0x100000000ULL + j) : static_cast<uint64_t>(nameOrId);
                groupCandidates.push_back({ key, leaf });
            } else if ((nameOrId & 0x80000000U) == 0) {
                uint16_t iconId = static_cast<uint16_t>(nameOrId & 0xFFFFU);
                if (!rtIcons[@(iconId)]) rtIcons[@(iconId)] = leaf;
            }
        }
    }

    if (groupCandidates.empty() || rtIcons.count == 0) return nil;
    std::sort(groupCandidates.begin(), groupCandidates.end(),
              [](const GroupCandidate& a, const GroupCandidate& b) { return a.sortKey < b.sortKey; });

    for (const auto& gc : groupCandidates) {
        const uint8_t* gb = static_cast<const uint8_t*>(gc.data.bytes);
        size_t glen = gc.data.length;
        if (glen < 6) continue;
        if (ReadU16LE(gb, 0) != 0 || ReadU16LE(gb, 2) != 1) continue;
        uint16_t declaredCount = ReadU16LE(gb, 4);
        uint16_t maxEntries = static_cast<uint16_t>(std::min<size_t>(declaredCount, (glen - 6) / 14));
        if (maxEntries == 0) continue;

        struct ResolvedIconFrame {
            uint8_t width;
            uint8_t height;
            uint8_t colorCount;
            uint8_t reserved;
            uint16_t planes;
            uint16_t bpp;
            NSData* payload;
        };
        std::vector<ResolvedIconFrame> frames;
        frames.reserve(maxEntries);

        for (uint16_t j = 0; j < maxEntries; j++) {
            size_t rec = 6 + static_cast<size_t>(j) * 14;
            uint16_t iconId = ReadU16LE(gb, rec + 12);
            NSData* payload = rtIcons[@(iconId)];
            if (payload.length == 0) continue;
            frames.push_back({
                gb[rec + 0],
                gb[rec + 1],
                gb[rec + 2],
                gb[rec + 3],
                ReadU16LE(gb, rec + 4),
                ReadU16LE(gb, rec + 6),
                payload,
            });
        }
        if (frames.empty()) continue;

        NSMutableData* ico = [NSMutableData dataWithCapacity:6 + frames.size() * 16 + 4096];
        AppendU16LE(ico, 0);
        AppendU16LE(ico, 1);
        AppendU16LE(ico, static_cast<uint16_t>(frames.size()));

        uint64_t nextOffset = 6ULL + static_cast<uint64_t>(frames.size()) * 16ULL;
        bool overflow = false;
        for (const auto& f : frames) {
            if (nextOffset + f.payload.length > UINT32_MAX) {
                overflow = true;
                break;
            }
            uint8_t whcr[4] = { f.width, f.height, f.colorCount, f.reserved };
            [ico appendBytes:whcr length:4];
            AppendU16LE(ico, f.planes);
            AppendU16LE(ico, f.bpp);
            AppendU32LE(ico, static_cast<uint32_t>(f.payload.length));
            AppendU32LE(ico, static_cast<uint32_t>(nextOffset));
            nextOffset += f.payload.length;
        }
        if (overflow) continue;
        for (const auto& f : frames) {
            [ico appendData:f.payload];
        }
        return ico;
    }
    return nil;
}

NSImage* _Nullable IconForExecutablePath(NSString* _Nullable exePath, NSString* _Nullable hostAppPath) {
    NSString* resolvedHost = hostAppPath;
    if (resolvedHost.length == 0 && exePath.length > 0) {
        resolvedHost = EnclosingAppBundlePath(exePath);
    }

    if (exePath.length > 0) {
        NSString* canExe = CanonicalPath(exePath);
        NSString* cacheKey = canExe.lowercaseString;
        bool knownEmptyPE = false;
        {
            std::lock_guard<std::mutex> lock(CacheMutex());
            id cached = ExecutableIconCache()[cacheKey];
            if (cached != nil) {
                if (cached != [NSNull null]) return static_cast<NSImage*>(cached);
                knownEmptyPE = true;
            }
        }

        if (!knownEmptyPE) {
            if ([[NSFileManager defaultManager] fileExistsAtPath:canExe]) {
                NSData* mapped = [NSData dataWithContentsOfFile:canExe options:NSDataReadingMappedIfSafe error:nil];
                NSData* icoData = mapped ? ExtractICODataFromPEData(mapped) : nil;
                NSImage* peImage = icoData.length > 0 ? [[NSImage alloc] initWithData:icoData] : nil;
                if (peImage != nil && peImage.representations.count > 0 && peImage.size.width > 0) {
                    std::lock_guard<std::mutex> lock(CacheMutex());
                    NSMutableDictionary* cache = ExecutableIconCache();
                    if (cache.count >= 256) [cache removeAllObjects];
                    cache[cacheKey] = peImage;
                    return peImage;
                }
            }

            std::lock_guard<std::mutex> lock(CacheMutex());
            NSMutableDictionary* cache = ExecutableIconCache();
            if (cache.count >= 256) [cache removeAllObjects];
            cache[cacheKey] = [NSNull null];
        }
    }

    if (resolvedHost.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:resolvedHost]) {
        return [[NSWorkspace sharedWorkspace] iconForFile:resolvedHost];
    }

    for (NSString* hostBundleID in WindowsCompatibilityHostBundleIDs()) {
        NSURL* url = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:hostBundleID];
        if (url.path.length > 0) {
            return [[NSWorkspace sharedWorkspace] iconForFile:url.path];
        }
    }
    return nil;
}

// MARK: - Low-Level Process Queries (PID-Reuse-Safe Cache + WindowServer)

static CachedProcSnapshot SnapshotProcess(pid_t pid) {
    CachedProcSnapshot snap;
    if (pid <= 0) return snap;

    struct proc_bsdinfo bsd = {};
    int bsdRet = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, static_cast<int>(sizeof(bsd)));
    uint64_t sec = (bsdRet >= static_cast<int>(sizeof(bsd))) ? bsd.pbi_start_tvsec : 0;
    uint64_t usec = (bsdRet >= static_cast<int>(sizeof(bsd))) ? bsd.pbi_start_tvusec : 0;

    if (sec != 0) {
        std::lock_guard<std::mutex> lock(CacheMutex());
        for (const auto& entry : ProcessSnapshotCache()) {
            if (entry.pid == pid && entry.startSec == sec && entry.startUsec == usec) {
                return entry;
            }
        }
    }

    snap.pid = pid;
    snap.startSec = sec;
    snap.startUsec = usec;

    char pathBuf[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(pid, pathBuf, sizeof(pathBuf)) > 0 && pathBuf[0] != '\0') {
        snap.execPath = [NSString stringWithUTF8String:pathBuf];
    }

    char nameBuf[MAXCOMLEN * 2 + 4] = {0};
    if (proc_name(pid, nameBuf, static_cast<uint32_t>(sizeof(nameBuf))) > 0 && nameBuf[0] != '\0') {
        snap.procName = [NSString stringWithUTF8String:nameBuf];
    } else if (snap.execPath.length > 0) {
        snap.procName = snap.execPath.lastPathComponent;
    } else if (bsdRet >= static_cast<int>(sizeof(bsd)) && bsd.pbi_comm[0] != '\0') {
        snap.procName = [NSString stringWithUTF8String:bsd.pbi_comm];
    }

    int mib[3] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t size = 0;
    if (sysctl(mib, 3, nullptr, &size, nullptr, 0) == 0 && size >= sizeof(int) + 2 && size <= 2 * 1024 * 1024) {
        NSMutableData* buf = [NSMutableData dataWithLength:size];
        if (sysctl(mib, 3, buf.mutableBytes, &size, nullptr, 0) == 0 && size >= sizeof(int)) {
            NSString* wineExe = nil;
            NSString* bottlePrefix = nil;
            ParseProcArgsBuffer(buf.bytes, size, &wineExe, &bottlePrefix);
            snap.wineExe = wineExe;
            snap.bottlePrefix = bottlePrefix;
        }
    }

    if (sec != 0) {
        std::lock_guard<std::mutex> lock(CacheMutex());
        auto& vec = ProcessSnapshotCache();
        if (vec.size() >= 256) vec.clear();
        vec.push_back(snap);
    }
    return snap;
}

static bool IsWindowServerProcess(pid_t pid) {
    if (pid <= 0) return false;
    ProcessSerialNumber psn = {0, 0};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return GetProcessForPID(pid, &psn) == noErr;
#pragma clang diagnostic pop
}

NSString* _Nullable GetProcessCWD(pid_t pid) {
    if (pid <= 0) return nil;
    struct proc_vnodepathinfo vpi = {};
    int ret = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, sizeof(vpi));
    if (ret < static_cast<int>(sizeof(vpi))) return nil;
    vpi.pvi_cdir.vip_path[sizeof(vpi.pvi_cdir.vip_path) - 1] = '\0';
    const char* path = vpi.pvi_cdir.vip_path;
    if (!path || path[0] == '\0') return nil;
    return [NSString stringWithUTF8String:path];
}

static bool IsWineOrWrapperProcess(NSString* bundleId, NSString* appName, NSString* execPath) {
    if (bundleId.length > 0) {
        NSString* bidLower = bundleId.lowercaseString;
        if ([bidLower hasPrefix:@"com.codeweavers."] ||
            [bidLower hasPrefix:@"com.isaacmarovitz.whisky"] ||
            [bidLower hasPrefix:@"org.winehq."] ||
            [bidLower hasPrefix:@"com.portingkit"] ||
            [bidLower hasPrefix:@"com.wineskin"]) {
            return true;
        }
    }
    if (AppBundleContainsWine(execPath)) {
        return true;
    }
    if (execPath.length > 0) {
        NSString* lower = execPath.lowercaseString;
        NSString* base = lower.lastPathComponent;
        if ([lower hasSuffix:@"/wine"] || [lower hasSuffix:@"/wine64"] ||
            [lower hasSuffix:@"/wine-preloader"] || [lower hasSuffix:@"/wine64-preloader"] ||
            [lower hasSuffix:@"/wine32on64-preloader"] ||
            [lower hasSuffix:@".exe"] ||
            [lower containsString:@"/crossover.app/"] || [lower containsString:@"/whisky.app/"] ||
            [lower containsString:@"/wine.app/"] || [lower containsString:@"/portingkit"] ||
            [lower containsString:@"/wineskin"] ||
            ProcessNameMatchesTruncated(base, @"wine64-preloader") ||
            ProcessNameMatchesTruncated(base, @"wine32on64-preloader")) {
            return true;
        }
    }
    if (appName.length > 0) {
        NSString* lower = appName.lowercaseString;
        if ([lower hasSuffix:@".exe"]) return true;
        if (bundleId.length == 0) {
            if ([lower containsString:@"wine"] || [lower containsString:@"crossover"] ||
                [lower containsString:@"whisky"] || [lower containsString:@"portingkit"] ||
                [lower containsString:@"wineskin"] ||
                ProcessNameMatchesTruncated(lower, @"wine64-preloader") ||
                ProcessNameMatchesTruncated(lower, @"wine32on64-preloader")) {
                return true;
            }
        }
    }
    return false;
}

static NSString* _Nullable DedicatedWrapperHostAppPath(NSString* _Nullable execPath,
                                                       NSString* _Nullable bundlePath,
                                                       NSString* _Nullable bundleId) {
    NSString* candidate = EnclosingAppBundlePath(execPath) ?: (bundlePath.length > 0 ? bundlePath : nil);
    if (candidate.length == 0) return nil;
    NSString* bid = bundleId.length > 0 ? bundleId : BundleIdentifierForAppBundle(candidate);
    if (IsMultiBottleHostBundleID(bid)) return nil;
    NSString* appNameLower = candidate.lastPathComponent.lowercaseString;
    if ([appNameLower isEqualToString:@"crossover.app"] ||
        [appNameLower isEqualToString:@"whisky.app"] ||
        [appNameLower hasPrefix:@"wine"]) {
        return nil;
    }
    if (AppBundleContainsWine(candidate) ||
        [bid.lowercaseString hasPrefix:@"com.portingkit"] ||
        [bid.lowercaseString hasPrefix:@"com.wineskin"]) {
        return candidate;
    }
    return nil;
}

// MARK: - Rule Matching

static bool PathPrefixMatches(NSString* candidate, NSString* target) {
    if (candidate.length == 0 || target.length <= 1) return false;
    NSString* prefix = [target stringByAppendingString:@"/"];
    if ([candidate isEqualToString:target] || [candidate hasPrefix:prefix]) return true;

    NSString* candCan = CanonicalPath(candidate);
    NSString* targCan = CanonicalPath(target);
    if (candCan.length > 0 && targCan.length > 1) {
        NSString* canPrefix = [targCan stringByAppendingString:@"/"];
        return [candCan isEqualToString:targCan] || [candCan hasPrefix:canPrefix];
    }
    return false;
}

static bool IsWindowsDriveTarget(NSString* lowerTarget) {
    if (lowerTarget.length < 2) return false;
    unichar drive = [lowerTarget characterAtIndex:0];
    if (drive < 'a' || drive > 'z') return false;
    if ([lowerTarget characterAtIndex:1] != ':') return false;
    return lowerTarget.length == 2 || [lowerTarget characterAtIndex:2] == '/';
}

static bool WineFolderMatches(NSString* normCwd,
                              NSString* derivedMacPath,
                              NSString* normBottle,
                              NSString* wineExeLower,
                              NSString* normTarget) {
    if (normTarget.length <= 1) return false;
    NSString* targetLower = normTarget.lowercaseString;
    if (IsWindowsDriveTarget(targetLower)) {
        if (wineExeLower.length == 0) return false;
        NSString* prefix = [targetLower stringByAppendingString:@"/"];
        return [wineExeLower isEqualToString:targetLower] || [wineExeLower hasPrefix:prefix];
    }
    if (PathPrefixMatches(normCwd, normTarget)) return true;
    if (normBottle.length > 0 && PathPrefixMatches(normBottle, normTarget)) return true;
    if (derivedMacPath.length > 0 && PathPrefixMatches(derivedMacPath, normTarget)) return true;
    return false;
}

static bool MatchesExeItem(NSString* itemNorm,
                           NSString* wineExe,
                           NSString* bottlePrefix,
                           NSString* frontPathLower,
                           NSString* displayName,
                           NSString* cwd,
                           bool isWine,
                           NSString* derivedMacPath) {
    NSString* itemLower = itemNorm.lowercaseString;
    NSString* exeName = itemLower.lastPathComponent;
    if (exeName.length == 0) return false;

    bool isBareFilename = ![itemLower containsString:@"/"];
    NSString* wineExeLower = NormalizeWinePath(wineExe).lowercaseString;

    if (isBareFilename) {
        NSString* suffixSlash = [@"/" stringByAppendingString:exeName];
        if (wineExeLower.length > 0 &&
            ([wineExeLower isEqualToString:itemLower] || [wineExeLower hasSuffix:suffixSlash])) {
            return true;
        }
        if (frontPathLower.length > 0 &&
            ([frontPathLower isEqualToString:itemLower] || [frontPathLower hasSuffix:suffixSlash])) {
            return true;
        }
        NSString* exeStem = [exeName stringByDeletingPathExtension];
        if ((isWine || wineExeLower.length > 0) && exeStem.length > 0 && displayName.length > 0 &&
            ([displayName.lowercaseString isEqualToString:exeStem] ||
             ProcessNameMatchesTruncated(displayName, exeStem))) {
            return true;
        }
        return false;
    }

    NSString* itemCanLower = CanonicalPath(itemNorm).lowercaseString;
    if (wineExeLower.length > 0 && [wineExeLower isEqualToString:itemLower]) return true;
    if (frontPathLower.length > 0 &&
        ([frontPathLower isEqualToString:itemLower] || [frontPathLower isEqualToString:itemCanLower])) {
        return true;
    }

    if (wineExeLower.length > 0) {
        NSString* derived = derivedMacPath.length > 0
            ? derivedMacPath
            : DeriveMacPathStringFromWineExe(wineExe, bottlePrefix, cwd, nil);
        NSString* derivedLower = NormalizeWinePath(derived).lowercaseString;
        NSString* derivedCanLower = CanonicalPath(derived).lowercaseString;
        if (derivedLower.length > 0 &&
            ([derivedLower isEqualToString:itemLower] ||
             [derivedLower isEqualToString:itemCanLower] ||
             [derivedCanLower isEqualToString:itemLower] ||
             [derivedCanLower isEqualToString:itemCanLower])) {
            return true;
        }
        if ([itemLower hasPrefix:@"z:/"]) {
            NSString* itemMac = [itemLower substringFromIndex:2];
            if ((frontPathLower.length > 0 && [frontPathLower isEqualToString:itemMac]) ||
                (derivedLower.length > 0 && [derivedLower isEqualToString:itemMac])) {
                return true;
            }
        }
    }
    return false;
}

static bool MatchesExcludedPathsWithContext(NSSet<NSString*>* excludedPaths,
                                            NSString* normFront,
                                            NSString* frontPathLower,
                                            NSString* normHost,
                                            NSString* displayName,
                                            NSString* wineExe,
                                            NSString* bottlePrefix,
                                            NSString* cwd,
                                            bool isWine,
                                            bool checkFrontPrefix) {
    if (excludedPaths.count == 0) return false;
    NSString* normCwd = isWine ? NormalizeWinePath(cwd) : @"";
    NSString* normBottle = isWine ? NormalizeWinePath(bottlePrefix) : @"";
    NSString* wineExeLower = isWine ? NormalizeWinePath(wineExe).lowercaseString : @"";
    NSString* derivedMacPath = isWine ? DeriveMacPathStringFromWineExe(wineExe, bottlePrefix, cwd, normFront) : nil;

    for (NSString* rawItem in excludedPaths) {
        if (![rawItem isKindOfClass:[NSString class]] || rawItem.length <= 1) continue;
        NSString* item = NormalizeWinePath(rawItem);
        if ([item.lowercaseString hasSuffix:@".exe"]) {
            if (isWine && MatchesExeItem(item, wineExe, bottlePrefix, frontPathLower, displayName, cwd, isWine, derivedMacPath)) {
                return true;
            }
            continue;
        }
        if (checkFrontPrefix && (PathPrefixMatches(normFront, item) || PathPrefixMatches(normHost, item))) {
            return true;
        }
        if (isWine && WineFolderMatches(normCwd, derivedMacPath, normBottle, wineExeLower, item)) {
            return true;
        }
    }
    return false;
}

bool WineMatchesExcludedPaths(pid_t pid, NSString* cwd, NSSet<NSString*>* excludedPaths) {
    const FrontAppState& st = CurrentState();
    bool matchesFront = (pid > 0 && pid == st.pid);
    NSString* wineExe = matchesFront ? st.wineExe : nil;
    NSString* bottlePrefix = matchesFront ? st.bottlePath : nil;
    NSString* frontPathLower = matchesFront ? CanonicalPath(st.path).lowercaseString : @"";
    NSString* normHost = matchesFront ? NormalizeWinePath(st.hostAppPath) : @"";
    NSString* displayName = matchesFront ? st.displayName : nil;
    bool isWine = matchesFront ? (st.isWine || wineExe.length > 0) : true;
    return MatchesExcludedPathsWithContext(excludedPaths, @"", frontPathLower, normHost, displayName, wineExe, bottlePrefix, cwd, isWine, false);
}

NSSet<NSString*>* ExpandExcludedPathsFromSet(NSSet<NSString*>* items) {
    NSMutableSet<NSString*>* paths = [NSMutableSet set];
    NSString* appSupport = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject ?: @"" stringByStandardizingPath];
    for (NSString* rawItem in items) {
        NSString* item = rawItem;
        if ([item hasPrefix:@"path:"] || [item hasPrefix:@"wine:"]) {
            item = [item substringFromIndex:5];
        }
        if (item.length == 0) continue;
        NSString* lower = item.lowercaseString;
        bool isWinPath = (item.length >= 3 && [item characterAtIndex:1] == ':' &&
                         ([item characterAtIndex:2] == '\\' || [item characterAtIndex:2] == '/')) ||
                         [item containsString:@"\\"] || [lower containsString:@"/drive_c/"] || [lower containsString:@"/dosdevices/"];
        if ([item hasPrefix:@"/"] || [lower hasSuffix:@".exe"] || isWinPath) {
            [paths addObject:item];
            NSString* can = CanonicalPath(item);
            if (can.length > 0) [paths addObject:can];
        } else if ([item containsString:@"."]) {
            if (appSupport.length > 0) [paths addObject:[appSupport stringByAppendingPathComponent:item]];
            NSURL* url = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:item];
            if (url.path.length > 0) {
                [paths addObject:url.path];
                NSString* appName = url.URLByDeletingPathExtension.lastPathComponent;
                if (appSupport.length > 0 && appName.length > 0) {
                    [paths addObject:[appSupport stringByAppendingPathComponent:appName]];
                }
            }
        }
    }
    return [paths copy];
}

bool FrontAppMatchesExcluded(NSSet<NSString*>* excludedSet,
                             NSSet<NSString*>* excludedPaths,
                             NSString* cwdOverride) {
    const FrontAppState& st = CurrentState();
    if (st.bundleId != nil && [excludedSet containsObject:st.bundleId]) return true;
    NSString* rawNoPrefix = [st.bundleId hasPrefix:@"path:"] ? [st.bundleId substringFromIndex:5] : nil;
    if (rawNoPrefix && [excludedSet containsObject:rawNoPrefix]) return true;

    if (st.hostAppPath.length > 0) {
        NSString* canHost = CanonicalPath(st.hostAppPath);
        if ([excludedSet containsObject:st.hostAppPath] ||
            [excludedSet containsObject:canHost] ||
            [excludedSet containsObject:[NSString stringWithFormat:@"path:%@", canHost]]) {
            return true;
        }
        NSString* hostBid = BundleIdentifierForAppBundle(st.hostAppPath);
        if (hostBid.length > 0 && [excludedSet containsObject:hostBid]) return true;
    }

    if (excludedPaths.count == 0) return false;

    bool isWine = (st.isWine || st.wineExe.length > 0);
    NSString* cwd = cwdOverride ?: ((st.pid > 0 && isWine) ? GetProcessCWD(st.pid) : nil);
    if (st.path.length == 0 && st.pid <= 0 && st.wineExe.length == 0 && cwd.length == 0 && st.hostAppPath.length == 0 && !isWine) {
        return false;
    }

    NSString* normFront = NormalizeWinePath(st.path);
    NSString* frontPathLower = CanonicalPath(normFront).lowercaseString;
    NSString* normHost = NormalizeWinePath(st.hostAppPath);
    if (MatchesExcludedPathsWithContext(excludedPaths, normFront, frontPathLower, normHost, st.displayName, st.wineExe, st.bottlePath, cwd, false, true)) {
        return true;
    }
    if (!isWine) return false;
    if (cwdOverride == nil && st.pid > 0) {
        return WineMatchesExcludedPaths(st.pid, cwd, excludedPaths);
    }
    return MatchesExcludedPathsWithContext(excludedPaths, normFront, frontPathLower, normHost, st.displayName, st.wineExe, st.bottlePath, cwd, true, false);
}

// MARK: - Running Application Resolution

static NSDictionary<NSString*, NSString*>* _Nullable FindChildWineExeForWrapperApp(pid_t parentPid,
                                                                                   NSString* wrapperAppPath,
                                                                                   NSString* fallbackName) {
    if (wrapperAppPath.length == 0) return nil;
    NSString* wrapperStd = CanonicalPath(wrapperAppPath);
    NSString* wrapperPrefix = [wrapperStd stringByAppendingString:@"/"];

    for (NSDictionary<NSString*, NSString*>* wineApp in RunningWineApps()) {
        NSString* bundleCan = CanonicalPath(wineApp[@"bundlePath"]);
        NSString* hostCan = CanonicalPath(wineApp[@"hostAppPath"]);
        NSString* bottleCan = CanonicalPath(wineApp[@"bottlePath"]);
        if ([hostCan isEqualToString:wrapperStd] ||
            [bundleCan hasPrefix:wrapperPrefix] ||
            [bottleCan hasPrefix:wrapperPrefix]) {
            NSMutableDictionary<NSString*, NSString*>* updatedDict = [wineApp mutableCopy];
            if (updatedDict[@"hostAppPath"].length == 0) updatedDict[@"hostAppPath"] = wrapperAppPath;
            return updatedDict;
        }
    }

    if (parentPid > 0) {
        int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_UID, static_cast<int>(getuid()) };
        size_t len = 0;
        if (sysctl(mib, 4, nullptr, &len, nullptr, 0) == 0 && len > 0 && len <= 64 * 1024 * 1024) {
            NSMutableData* buf = [NSMutableData dataWithLength:len + sizeof(struct kinfo_proc) * 8];
            len = buf.length;
            if (sysctl(mib, 4, buf.mutableBytes, &len, nullptr, 0) == 0 && len >= sizeof(struct kinfo_proc)) {
                size_t count = len / sizeof(struct kinfo_proc);
                const struct kinfo_proc* procs = static_cast<const struct kinfo_proc*>(buf.bytes);
                for (size_t i = 0; i < count; i++) {
                    if (procs[i].kp_eproc.e_ppid != parentPid) continue;
                    pid_t childPid = procs[i].kp_proc.p_pid;
                    CachedProcSnapshot snap = SnapshotProcess(childPid);
                    if (snap.wineExe.length == 0) continue;

                    NSString* normWine = NormalizeWinePath(TrimQuotesAndWhitespace(snap.wineExe));
                    NSString* exeName = normWine.lastPathComponent;
                    NSString* stem = [exeName stringByDeletingPathExtension];
                    NSString* cwd = GetProcessCWD(childPid);
                    NSString* resolvedPath = ResolveMacPathFromWineExe(normWine, snap.bottlePrefix, cwd, snap.execPath);
                    NSString* identifier = resolvedPath.length > 0
                        ? resolvedPath
                        : [NSString stringWithFormat:@"wine:%@", normWine.lowercaseString];
                    NSString* display = stem.length > 0 ? stem : (fallbackName.length > 0 ? fallbackName : @"Wine App");
                    return @{
                        @"id": identifier,
                        @"name": display,
                        @"bundlePath": resolvedPath ?: wrapperAppPath,
                        @"hostAppPath": wrapperAppPath,
                        @"bottlePath": snap.bottlePrefix ?: @"",
                        @"wineExe": snap.wineExe ?: @""
                    };
                }
            }
        }
    }
    return nil;
}

static void ResolveIdentityForRunningApp(NSRunningApplication* app,
                                         NSString** outIdentifier,
                                         NSString** outDisplayName,
                                         NSString** outPath,
                                         NSString** outWineExe,
                                         NSString** outBottlePath,
                                         NSString** outHostAppPath,
                                         bool* outIsWine,
                                         bool* outUnresolvedRawWine) {
    pid_t pid = app.processIdentifier;
    CachedProcSnapshot snap = SnapshotProcess(pid);

    NSString* bid = app.bundleIdentifier.length > 0 ? app.bundleIdentifier : nil;
    NSString* bundlePath = app.bundleURL.path;
    NSString* execPath = snap.execPath.length > 0 ? snap.execPath : (app.executableURL.path ?: bundlePath);
    bool isWine = IsWineOrWrapperProcess(bid, app.localizedName ?: snap.procName, execPath);
    NSString* wineExe = isWine ? snap.wineExe : nil;
    NSString* bottlePrefix = isWine ? snap.bottlePrefix : nil;
    NSString* dedicatedWrapper = isWine ? DedicatedWrapperHostAppPath(execPath, bundlePath, bid) : nil;

    if (outIsWine) *outIsWine = isWine;
    if (outWineExe) *outWineExe = wineExe;
    if (outBottlePath) *outBottlePath = bottlePrefix;
    if (outHostAppPath) *outHostAppPath = dedicatedWrapper;

    if (isWine && wineExe.length > 0) {
        NSString* normWine = NormalizeWinePath(TrimQuotesAndWhitespace(wineExe));
        NSString* exeName = normWine.lastPathComponent;
        NSString* stem = [exeName stringByDeletingPathExtension];
        NSString* cwd = GetProcessCWD(pid);
        NSString* resolvedPath = ResolveMacPathFromWineExe(normWine, bottlePrefix, cwd, execPath);
        NSString* identifier = resolvedPath.length > 0
            ? resolvedPath
            : [NSString stringWithFormat:@"wine:%@", normWine.lowercaseString];
        if (outUnresolvedRawWine) *outUnresolvedRawWine = false;
        if (outIdentifier) *outIdentifier = identifier;
        if (outDisplayName) *outDisplayName = stem.length > 0 ? stem : (app.localizedName.length > 0 ? app.localizedName : (exeName.length > 0 ? exeName : @"Wine App"));
        if (outPath) *outPath = resolvedPath.length > 0 ? resolvedPath : (dedicatedWrapper ?: (execPath ?: bundlePath));
        return;
    }

    if (isWine && !IsMultiBottleHostBundleID(bid) && dedicatedWrapper.length > 0) {
        NSDictionary<NSString*, NSString*>* child = FindChildWineExeForWrapperApp(pid, dedicatedWrapper, app.localizedName ?: @"Wine App");
        if (child != nil) {
            if (outUnresolvedRawWine) *outUnresolvedRawWine = false;
            if (outIdentifier) *outIdentifier = child[@"id"];
            if (outDisplayName) *outDisplayName = child[@"name"];
            if (outPath) *outPath = child[@"bundlePath"];
            if (outWineExe) *outWineExe = child[@"wineExe"];
            if (outBottlePath) *outBottlePath = child[@"bottlePath"];
            if (outHostAppPath) *outHostAppPath = child[@"hostAppPath"];
            return;
        }
    }

    if (outUnresolvedRawWine) *outUnresolvedRawWine = (isWine && wineExe.length == 0 && bid.length == 0);

    NSString* resolvedHostBid = nil;
    NSString* resolvedHostPath = ResolveHostAppBundlePath(execPath ?: bundlePath, &resolvedHostBid);
    if (bid.length == 0 && resolvedHostBid.length > 0) bid = resolvedHostBid;
    if (bundlePath.length == 0 && resolvedHostPath.length > 0) bundlePath = resolvedHostPath;
    if (outHostAppPath && resolvedHostPath.length > 0 && !dedicatedWrapper) {
        *outHostAppPath = resolvedHostPath;
    }

    NSString* steamGame = SteamGameNameForPath(execPath);
    if (steamGame.length > 0 && IsSteamHostBundleID(bid)) {
        bid = nil;
        bundlePath = nil;
        resolvedHostPath = nil;
    }

    if (bid.length > 0) {
        if (outIdentifier) *outIdentifier = bid;
        if (outDisplayName) {
            NSString* hostName = resolvedHostPath.length > 0
                ? [[NSFileManager defaultManager] displayNameAtPath:resolvedHostPath]
                : nil;
            if ([hostName.lowercaseString hasSuffix:@".app"]) hostName = [hostName substringToIndex:hostName.length - 4];
            *outDisplayName = app.localizedName.length > 0 ? app.localizedName : (hostName.length > 0 ? hostName : bid);
        }
        if (outPath) *outPath = bundlePath ?: execPath;
    } else if (execPath.length > 0) {
        NSString* canExec = CanonicalPath(execPath);
        if (outIdentifier) *outIdentifier = [NSString stringWithFormat:@"path:%@", canExec];
        if (outDisplayName) {
            if (steamGame.length > 0 && resolvedHostPath.length == 0) {
                *outDisplayName = steamGame;
            } else {
                *outDisplayName = app.localizedName.length > 0 ? app.localizedName : canExec.lastPathComponent;
            }
        }
        if (outPath) *outPath = canExec;
    } else {
        NSString* localName = app.localizedName ?: snap.procName;
        if (outIdentifier) *outIdentifier = localName.length > 0 ? [NSString stringWithFormat:@"name:%@", localName] : @"UnknownApp";
        if (outDisplayName) *outDisplayName = localName.length > 0 ? localName : @"UnknownApp";
        if (outPath) *outPath = bundlePath;
    }
}

void QueryFrontMostApp() {
    NSRunningApplication* front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (IsIgnoredFrontApp(front)) return;

    NSString* resolvedId = nil;
    NSString* resolvedName = nil;
    NSString* resolvedPath = nil;
    NSString* resolvedWineExe = nil;
    NSString* resolvedBottlePath = nil;
    NSString* resolvedHostAppPath = nil;
    bool isWine = false;
    ResolveIdentityForRunningApp(front, &resolvedId, &resolvedName, &resolvedPath, &resolvedWineExe, &resolvedBottlePath, &resolvedHostAppPath, &isWine, nullptr);

    FrontAppState& st = CurrentState();
    st.bundleId = resolvedId ?: @"UnknownApp";
    st.displayName = resolvedName ?: st.bundleId;
    st.path = resolvedPath;
    st.wineExe = resolvedWineExe;
    st.bottlePath = resolvedBottlePath;
    st.hostAppPath = resolvedHostAppPath;
    st.isWine = isWine;
    st.pid = front.processIdentifier;
}

bool ClearFrontAppIfDead() {
    FrontAppState& st = CurrentState();
    if (st.pid > 0 && kill(st.pid, 0) != 0 && errno == ESRCH) {
        st.bundleId = @"UnknownApp";
        st.displayName = @"UnknownApp";
        st.path = nil;
        st.wineExe = nil;
        st.bottlePath = nil;
        st.hostAppPath = nil;
        st.isWine = false;
        st.pid = 0;
        st.excluded = false;
        st.isBrowser = false;
        return true;
    }
    return false;
}

bool HasSmartSwitchContext() {
    NSString* bid = CurrentState().bundleId;
    return bid.length > 0 && ![bid isEqualToString:@"UnknownApp"];
}

NSString* FrontAppDisplayName() {
    const FrontAppState& st = CurrentState();
    if (st.displayName.length > 0 && ![st.displayName isEqualToString:@"UnknownApp"]) {
        return st.displayName;
    }
    NSRunningApplication* a = [NSRunningApplication runningApplicationsWithBundleIdentifier:st.bundleId].firstObject;
    return a.localizedName ?: st.bundleId;
}

void UpdateExclusionSet(NSArray* rawItems) {
    NSMutableSet<NSString*>* excludedSet = [NSMutableSet set];
    for (id rawItem in (rawItems ?: @[])) {
        if ([rawItem isKindOfClass:[NSString class]] && ((NSString*)rawItem).length > 0) {
            [excludedSet addObject:(NSString*)rawItem];
        }
    }
    _excludedApps = [excludedSet copy];
    _excludedPaths = ExpandExcludedPathsFromSet(_excludedApps);
}

void UpdateFrontExcluded() {
    FrontAppState& st = CurrentState();
    st.excluded = FrontAppMatchesExcluded(_excludedApps, _excludedPaths);
    st.isBrowser = !st.excluded && IsSupportedBrowserBundle(st.bundleId);
}

bool FrontAppMatchesIdentifier(NSString* identifier) {
    if (identifier.length == 0 || !HasSmartSwitchContext()) return false;
    NSSet<NSString*>* singleSet = [NSSet setWithObject:identifier];
    NSSet<NSString*>* expanded = ExpandExcludedPathsFromSet(singleSet);
    return FrontAppMatchesExcluded(singleSet, expanded);
}

NSDictionary<NSString*, NSString*>* ResolveRunningApp(NSRunningApplication* app) {
    if (IsIgnoredFrontApp(app)) return nil;
    NSString* resolvedId = nil;
    NSString* resolvedName = nil;
    NSString* resolvedPath = nil;
    NSString* hostAppPath = nil;
    bool unresolvedRawWine = false;
    ResolveIdentityForRunningApp(app, &resolvedId, &resolvedName, &resolvedPath, nullptr, nullptr, &hostAppPath, nullptr, &unresolvedRawWine);
    if (unresolvedRawWine || resolvedId.length == 0) return nil;
    return @{
        @"id": resolvedId,
        @"name": resolvedName ?: resolvedId,
        @"bundlePath": resolvedPath ?: @"",
        @"hostAppPath": hostAppPath ?: @""
    };
}

NSArray<NSDictionary<NSString*, NSString*>*>* RunningWineApps() {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_UID, static_cast<int>(getuid()) };
    size_t length = 0;
    if (sysctl(mib, 4, nullptr, &length, nullptr, 0) != 0 || length == 0 || length > 64 * 1024 * 1024) return @[];

    NSMutableData* procData = [NSMutableData dataWithLength:length + sizeof(struct kinfo_proc) * 8];
    length = procData.length;
    if (sysctl(mib, 4, procData.mutableBytes, &length, nullptr, 0) != 0 || length < sizeof(struct kinfo_proc)) {
        return @[];
    }

    size_t count = length / sizeof(struct kinfo_proc);
    const struct kinfo_proc* procs = static_cast<const struct kinfo_proc*>(procData.bytes);
    pid_t selfPid = getpid();
    NSMutableArray<NSDictionary<NSString*, NSString*>*>* results = [NSMutableArray array];
    NSMutableSet<NSString*>* seenKeys = [NSMutableSet set];

    for (size_t i = 0; i < count; i++) {
        const struct kinfo_proc& kp = procs[i];
        pid_t pid = kp.kp_proc.p_pid;
        if (pid <= 0 || pid == selfPid || kp.kp_proc.p_stat == SZOMB) continue;

        NSString* commName = [NSString stringWithUTF8String:kp.kp_proc.p_comm];
        CachedProcSnapshot snap = SnapshotProcess(pid);
        NSString* execPath = snap.execPath;
        if (!IsWineOrWrapperProcess(nil, snap.procName ?: commName, execPath)) continue;

        NSString* wineExe = snap.wineExe;
        if (wineExe.length == 0) continue;

        NSString* normWine = NormalizeWinePath(TrimQuotesAndWhitespace(wineExe));
        NSString* cwd = GetProcessCWD(pid);
        NSString* resolvedPath = ResolveMacPathFromWineExe(normWine, snap.bottlePrefix, cwd, execPath);
        NSString* hostAppPath = DedicatedWrapperHostAppPath(execPath, nil, nil);
        NSString* identifier = resolvedPath.length > 0
            ? resolvedPath
            : [NSString stringWithFormat:@"wine:%@", normWine.lowercaseString];

        NSString* idKey = identifier.lowercaseString;
        NSString* wineKey = normWine.lowercaseString;
        if ([seenKeys containsObject:idKey] || [seenKeys containsObject:wineKey]) continue;
        [seenKeys addObject:idKey];
        [seenKeys addObject:wineKey];
        if (resolvedPath.length > 0) [seenKeys addObject:CanonicalPath(resolvedPath).lowercaseString];

        NSString* exeName = normWine.lastPathComponent;
        NSString* stem = [exeName stringByDeletingPathExtension];
        [results addObject:@{
            @"id": identifier,
            @"name": stem.length > 0 ? stem : (exeName.length > 0 ? exeName : @"Wine App"),
            @"bundlePath": resolvedPath ?: @"",
            @"hostAppPath": hostAppPath ?: @"",
            @"bottlePath": snap.bottlePrefix ?: @"",
            @"wineExe": wineExe ?: @""
        }];
    }
    return results;
}

NSArray<NSDictionary<NSString*, NSString*>*>* RunningRawExecutableApps() {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_UID, static_cast<int>(getuid()) };
    size_t length = 0;
    if (sysctl(mib, 4, nullptr, &length, nullptr, 0) != 0 || length == 0 || length > 64 * 1024 * 1024) return @[];

    NSMutableData* procData = [NSMutableData dataWithLength:length + sizeof(struct kinfo_proc) * 8];
    length = procData.length;
    if (sysctl(mib, 4, procData.mutableBytes, &length, nullptr, 0) != 0 || length < sizeof(struct kinfo_proc)) {
        return @[];
    }

    size_t count = length / sizeof(struct kinfo_proc);
    const struct kinfo_proc* procs = static_cast<const struct kinfo_proc*>(procData.bytes);
    pid_t selfPid = getpid();
    NSMutableArray<NSDictionary<NSString*, NSString*>*>* results = [NSMutableArray array];
    NSMutableSet<NSString*>* seenKeys = [NSMutableSet set];

    for (size_t i = 0; i < count; i++) {
        const struct kinfo_proc& kp = procs[i];
        pid_t pid = kp.kp_proc.p_pid;
        if (pid <= 0 || pid == selfPid || kp.kp_proc.p_stat == SZOMB) continue;
        if (!IsWindowServerProcess(pid)) continue;

        CachedProcSnapshot snap = SnapshotProcess(pid);
        NSString* execPath = snap.execPath;
        if (execPath.length == 0) continue;

        NSString* steamGame = SteamGameNameForPath(execPath);
        if (steamGame.length == 0) continue;
        if (IsWineOrWrapperProcess(nil, snap.procName, execPath) || IsIgnoredSteamHelperBinary(execPath)) continue;

        NSString* resolvedBid = nil;
        NSString* hostApp = ResolveHostAppBundlePath(execPath, &resolvedBid);
        if (hostApp.length > 0 && resolvedBid.length > 0) continue;

        NSString* canExec = CanonicalPath(execPath);
        NSString* identifier = [NSString stringWithFormat:@"path:%@", canExec];
        if ([seenKeys containsObject:identifier.lowercaseString]) continue;
        [seenKeys addObject:identifier.lowercaseString];

        [results addObject:@{
            @"id": identifier,
            @"name": steamGame,
            @"bundlePath": canExec,
            @"hostAppPath": @""
        }];
    }
    return results;
}

} // namespace NevikeyAppContext
