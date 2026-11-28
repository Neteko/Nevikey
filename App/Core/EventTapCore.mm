//
//  EventTapCore.mm
//  Nevikey 1.0
//
//  Asymmetric bilingual core:
//  - V mode (vLanguage == 1): Vietnamese Telex + bilingual English auto-restore, always stays in V mode.
//  - E mode (vLanguage == 0): strict pass-through, never auto-switches E -> V.
//  - Held keys (autorepeat != 0) reset composition and pass through untouched.
//

#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <IOKit/hidsystem/IOLLEvent.h>
#import <atomic>
#import <string>
#import <vector>
#import "Engine.h"
#import "SmartSwitchKey.h"
#import "Vietnamese.h"
#import "NevikeyCore.h"
#import "AppContext.h"
#import "LayoutCompat.h"

NSNotificationName const NevikeyLanguageDidChangeNotification = @"NevikeyLanguageDidChange";
NSNotificationName const NevikeyRunningDidChangeNotification = @"NevikeyRunningDidChange";
NSNotificationName const NevikeySecureInputDidChangeNotification = @"NevikeySecureInputDidChange";

// Engine globals (declared extern in Engine.h)
int vLanguage = 1;
int vSwitchKeyStatus = 0x7A000206;
int vCheckSpelling = 1;
int vUseModernOrthography = 1;
int vRestoreIfWrongSpelling = 1;
int vUseSmartSwitchKey = 1;
int vOtherLanguage = 1;
int vAutoSwitchByTyping = 1;
int vPerformLayoutCompat = 0;

#define PLAIN_ARROW ((_keycode == KEY_LEFT || _keycode == KEY_RIGHT) && \
                     !(_flag & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift)))
#define PLAIN_NUMPAD_ENTER (_keycode == KEY_ENTER && \
                            !(_flag & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate)))
#define OTHER_CONTROL_KEY ((_flag & kCGEventFlagMaskCommand) || (_flag & kCGEventFlagMaskControl) || \
                           (_flag & kCGEventFlagMaskAlternate) || (_flag & kCGEventFlagMaskSecondaryFn) || \
                           (_flag & kCGEventFlagMaskNumericPad) || (_flag & kCGEventFlagMaskHelp))
#define MODIFIER_FLAGS (kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand | kCGEventFlagMaskShift)

@interface NevikeyCore (InputSourcePrivate)
+ (void)handleInputSourceNotification:(NSNotification *)note;
@end

namespace {

static int64_t GetNevikeyEventTag(void) {
    static int64_t sEventTag = 0;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        arc4random_buf(&sEventTag, sizeof(sEventTag));
        if (sEventTag == 0) arc4random_buf(&sEventTag, sizeof(sEventTag));
    });
    return sEventTag;
}
#define NEVIKEY_EVENT_TAG GetNevikeyEventTag()

static void PlaySwitchSound(int language) {
    static NSSound* vi = nil;
    static NSSound* en = nil;
    if (!vi || !en) {
        NSBundle* bundle = [NSBundle mainBundle];
        NSURL* viUrl = [bundle URLForResource:@"SwitchToVietnamese" withExtension:@"caf"]
                    ?: [bundle URLForResource:@"SwitchToVietnamese" withExtension:@"caf" subdirectory:@"Sounds"];
        NSURL* enUrl = [bundle URLForResource:@"SwitchToEnglish" withExtension:@"caf"]
                    ?: [bundle URLForResource:@"SwitchToEnglish" withExtension:@"caf" subdirectory:@"Sounds"];
        if (viUrl) vi = [[NSSound alloc] initWithContentsOfURL:viUrl byReference:YES];
        if (enUrl) en = [[NSSound alloc] initWithContentsOfURL:enUrl byReference:YES];
    }
    NSSound* s = (language == 1) ? vi : en;
    if (!s) { NSBeep(); return; }
    [s stop];
    [s play];
}

// Event tap & keyboard state
static CFMachPortRef _eventTap = NULL;
static CFRunLoopSourceRef _runLoopSource = NULL;
static int _externalInvalidationCount = 0;
static id sInputSourceChangeObserver = nil;
static id sWakeObserver = nil;
static BOOL _inited = NO;
static BOOL _stateLoaded = NO;
static BOOL _smartSwitchLoadedNonEmpty = NO;
static BOOL _smartSwitchModified = NO;
static bool _smartSwitchSavePending = false;
static bool _otherInputLanguage = false;
static std::atomic<bool> _recordingHotkey{false};

static CGEventSourceRef myEventSource = NULL;
static CGEventTapProxy _proxy = NULL;
static vKeyHookState* pData = nullptr;
static CGKeyCode _keycode = 0;
static CGEventFlags _flag = 0;
static CGEventFlags _lastFlag = 0;
static bool _modifierChordUsed = false;
static bool _focusShortcutModUsed = false;
static bool _lastObservedSecureInput = false;

static constexpr int kRecentPhysicalKeyCount = 8;
static CGKeyCode _recentPhysicalKeys[kRecentPhysicalKeyCount] = {
    0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF
};
#if defined(DEBUG) || defined(TESTING)
static CGKeyCode _lastPostTextKeyCode = 0xFFFF;
static CGEventFlags _lastPostTextDownFlags = 0;
static CGEventFlags _lastPostTextUpFlags = 0;
static CGKeyCode _lastSendKeyCode = 0xFFFF;
static CGEventFlags _lastSendKeyDownFlags = 0;
static CGEventFlags _lastSendKeyUpFlags = 0;
static CGKeyCode _prevSendNavKeyCode = 0xFFFF;
static CGEventFlags _prevSendNavDownFlags = 0;
static CGEventFlags _prevSendNavUpFlags = 0;
static CGKeyCode _lastSendNavKeyCode = 0xFFFF;
static CGEventFlags _lastSendNavDownFlags = 0;
static CGEventFlags _lastSendNavUpFlags = 0;
static CGEventFlags _testDirtyEventFlags = 0;
static bool _testHeldKeyOverrideActive = false;
static uint64_t _testHeldKeyMask = 0;
#endif

// Async AX browser address bar & Spotlight inspection state
enum SpotlightSlotIndex {
    kSpotlightSlotCampo = 0,
    kSpotlightSlotClassic = 1,
    kSpotlightSlotCount = 2,
};
struct SpotlightObserverSlot {
    std::atomic<pid_t> pid{0};
    pid_t observerPid = 0; // main-thread only: PID bound to observer/appElement
    AXObserverRef observer = NULL;
    AXUIElementRef appElement = NULL;
};
static SpotlightObserverSlot _spotlightSlots[kSpotlightSlotCount];
static std::atomic<pid_t> _activeSpotlightPid{0};
static pid_t _lastKnownNonSpotlightTargetPid = 0;
static bool _spotlightNeedsPostDeleteSync = false;
static std::atomic<bool> _isFrontAppBrowser{false};
static std::atomic<bool> _cachedIsAddressBar{false};
static std::atomic<bool> _spotlightFocused{false};
static std::atomic<bool> _cachedIsSpotlightTextField{false};
static std::atomic<uint64_t> _axGen{0};
static bool _focusMayHaveChanged = false;
static int vSpotlightMode = 0; // 0 = follow macOS system language, 1 = always English (E), 2 = always Vietnamese (V)
static int _testSystemLanguageOverride = -1; // -1 = live macOS system language, 0 = E, 1 = V
static int _testSpotlightOnScreenOverride = -1; // -1 = live CGWindowList, 0 = offscreen, 1 = onscreen
#if defined(DEBUG) || defined(TESTING)
static bool _hasTestSpotlightTextBeforeCaretOverride = false;
static NSString* _testSpotlightTextBeforeCaretOverride = nil;
#endif
static bool _spotlightOverrideActive = false;
static int _spotlightSavedLang = 1;
static id sSpotlightLaunchObserver = nil;
static id sSpotlightTerminateObserver = nil;
static id sSpotlightHideObserver = nil;

// Mid-word doubled-tone completion state (active only in V mode for the remainder of one English word)
static bool _enAfterDouble = false;
static Uint32 _doubleKeys[MAX_BUFF];
static int _doubleCount = 0;
static bool _doubleValid = true;

// Backspace undo state for automatic bilingual English correction
struct AutoFixUndo {
    bool active;
    int removeCount;
    UniChar text[MAX_BUFF + 1];
    int textCount;
    int language;
};
static AutoFixUndo _autoFixUndo = {};

static dispatch_queue_t AXFocusQueue(void) {
    static dispatch_queue_t q = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        q = dispatch_queue_create("com.nevikey.axFocusQueue", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

static bool IsAllowedSingleHotKey(int key) {
    switch (key) {
        case 50: // `
        case 122: case 120: case 99: case 118: case 96: case 97: case 98: case 100:
        case 101: case 109: case 103: case 111: case 105: case 107: case 113: case 106:
        case 64: case 79: case 80: case 90: // F1..F20
            return true;
        default:
            return false;
    }
}

static bool IsLetterKey(const Uint16& key) {
    switch (key) {
        case KEY_A: case KEY_B: case KEY_C: case KEY_D: case KEY_E: case KEY_F: case KEY_G: case KEY_H: case KEY_I:
        case KEY_J: case KEY_K: case KEY_L: case KEY_M: case KEY_N: case KEY_O: case KEY_P: case KEY_Q: case KEY_R:
        case KEY_S: case KEY_T: case KEY_U: case KEY_V: case KEY_W: case KEY_X: case KEY_Y: case KEY_Z:
            return true;
    }
    return false;
}

static UniChar CharacterOf(const Uint32& data) {
    if (data & CHAR_CODE_MASK) return (UniChar)(data & 0xFFFF);
    return (UniChar)keyCodeToCharacter(data);
}

static void ResetRecentPhysicalKeys(void) {
    for (int i = 0; i < kRecentPhysicalKeyCount; i++) {
        _recentPhysicalKeys[i] = 0xFFFF;
    }
}

static void RecordPhysicalKeyDown(CGKeyCode key) {
    if (key >= 0x80) return;
    int shiftEnd = kRecentPhysicalKeyCount - 1;
    for (int i = 0; i < kRecentPhysicalKeyCount; i++) {
        if (_recentPhysicalKeys[i] == key) {
            shiftEnd = i;
            break;
        }
    }
    for (int i = shiftEnd; i > 0; i--) {
        _recentPhysicalKeys[i] = _recentPhysicalKeys[i - 1];
    }
    _recentPhysicalKeys[0] = key;
}

static bool IsRecentPhysicalKey(CGKeyCode key, int limit) {
    int count = (limit < kRecentPhysicalKeyCount) ? limit : kRecentPhysicalKeyCount;
    for (int i = 0; i < count; i++) {
        if (_recentPhysicalKeys[i] == key) return true;
    }
    return false;
}

static bool IsPhysicalKeyDown(CGKeyCode key) {
#if defined(DEBUG) || defined(TESTING)
    if (_testHeldKeyOverrideActive) {
        return key < 64 && ((_testHeldKeyMask & (1ULL << key)) != 0);
    }
#endif
    return CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, key) ||
           CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, key);
}

static CGKeyCode PickPostTextVirtualKey(void) {
    // Exclude KEY_A (0) because physical 'a' overlaps with mid-word rollover across apps.
    static const CGKeyCode kPostTextKeyPool[] = {
        KEY_Q, KEY_K, KEY_V, KEY_B, KEY_G, KEY_P,
        KEY_M, KEY_L, KEY_N, KEY_C, KEY_T, KEY_H
    };
    static const CGKeyCode kNonALetterKeys[] = {
        KEY_B, KEY_C, KEY_D, KEY_E, KEY_F, KEY_G, KEY_H, KEY_I, KEY_J,
        KEY_K, KEY_L, KEY_M, KEY_N, KEY_O, KEY_P, KEY_Q, KEY_R, KEY_S,
        KEY_T, KEY_U, KEY_V, KEY_W, KEY_X, KEY_Y, KEY_Z
    };
    for (CGKeyCode kc : kPostTextKeyPool) {
        if (!IsRecentPhysicalKey(kc, kRecentPhysicalKeyCount) && !IsPhysicalKeyDown(kc)) {
            return kc;
        }
    }
    for (int limit : { kRecentPhysicalKeyCount, 2 }) {
        for (CGKeyCode kc : kNonALetterKeys) {
            if (!IsPhysicalKeyDown(kc) && !IsRecentPhysicalKey(kc, limit)) {
                return kc;
            }
        }
    }
    for (CGKeyCode kc : kPostTextKeyPool) {
        if (kc != _recentPhysicalKeys[0]) return kc;
    }
    return KEY_Q;
}

static void ResetDoubleWord() {
    _enAfterDouble = false;
    _doubleCount = 0;
    _doubleValid = true;
}

static void ResetEngineSession(void) {
    ResetDoubleWord();
    _autoFixUndo.active = false;
    _spotlightNeedsPostDeleteSync = false;
    vAutoSwitchForget();
    startNewSession();
}

enum AncestorRoleClass {
    kAncestorOther = 0,
    kAncestorWebArea = 1,
    kAncestorChromeBoundary = 2,
};

static AncestorRoleClass ClassifyAncestorRole(CFStringRef role) {
    if (!role) return kAncestorOther;
    if (CFStringCompare(role, CFSTR("AXWebArea"), 0) == kCFCompareEqualTo) {
        return kAncestorWebArea;
    }
    if (CFStringCompare(role, kAXToolbarRole, 0) == kCFCompareEqualTo ||
        CFStringCompare(role, kAXWindowRole, 0) == kCFCompareEqualTo ||
        CFStringCompare(role, kAXApplicationRole, 0) == kCFCompareEqualTo) {
        return kAncestorChromeBoundary;
    }
    return kAncestorOther;
}

static bool HasAXAttributeNonNull(AXUIElementRef element, CFStringRef attr) {
    if (!element || !attr) return false;
    CFTypeRef val = NULL;
    if (AXUIElementCopyAttributeValue(element, attr, &val) == kAXErrorSuccess && val) {
        CFRelease(val);
        return true;
    }
    return false;
}

static bool IsWebContentFromAncestorRoles(NSArray<NSString*>* ancestorRoles, bool hasStartTextMarker) {
    NSUInteger count = ancestorRoles.count;
    for (NSUInteger hop = 0; hop < count; hop++) {
        AncestorRoleClass cls = ClassifyAncestorRole((__bridge CFStringRef)ancestorRoles[hop]);
        if (cls == kAncestorWebArea) return true;
        if (cls == kAncestorChromeBoundary) return false;
        if (hop == 8 && hasStartTextMarker) return true;
    }
    if (count == 0) return hasStartTextMarker;
    return true;
}

static bool IsAXWebContentElement(AXUIElementRef element) {
    if (!element) return false;
    // Chromium exposes AXDOMIdentifier / AXDOMClassList on all AXPlatformNodeCocoa views
    // including native OmniboxViewViews, so classify solely by ancestor chain + AXStartTextMarker.
    static CFStringRef kStartTextMarkerAttr = CFSTR("AXStartTextMarker");

    AXUIElementRef cur = (AXUIElementRef)CFRetain(element);
    bool sawAnyParent = false;
    bool hasStartTextMarker = false;
    bool checkedStartTextMarker = false;
    auto checkStartTextMarker = [&]() -> bool {
        if (!checkedStartTextMarker) {
            checkedStartTextMarker = true;
            hasStartTextMarker = HasAXAttributeNonNull(element, kStartTextMarkerAttr);
        }
        return hasStartTextMarker;
    };

    for (int hop = 0; hop < 64 && cur != NULL; hop++) {
        CFTypeRef parentVal = NULL;
        if (AXUIElementCopyAttributeValue(cur, kAXParentAttribute, &parentVal) != kAXErrorSuccess || !parentVal) break;
        if (CFGetTypeID(parentVal) != AXUIElementGetTypeID()) {
            CFRelease(parentVal);
            break;
        }
        AXUIElementRef parent = (AXUIElementRef)parentVal;
        if (CFEqual(parent, cur)) {
            CFRelease(parent);
            break;
        }
        sawAnyParent = true;
        AXUIElementSetMessagingTimeout(parent, 0.02f);
        CFTypeRef roleVal = NULL;
        AncestorRoleClass cls = kAncestorOther;
        if (AXUIElementCopyAttributeValue(parent, kAXRoleAttribute, &roleVal) == kAXErrorSuccess && roleVal) {
            if (CFGetTypeID(roleVal) == CFStringGetTypeID()) {
                cls = ClassifyAncestorRole((CFStringRef)roleVal);
            }
            CFRelease(roleVal);
        }
        CFRelease(cur);
        cur = parent;
        if (cls == kAncestorWebArea) {
            CFRelease(cur);
            return true;
        }
        if (cls == kAncestorChromeBoundary) {
            CFRelease(cur);
            return false;
        }
        if (hop == 8 && checkStartTextMarker()) {
            CFRelease(cur);
            return true;
        }
    }
    if (cur) CFRelease(cur);
    if (!sawAnyParent) {
        return checkStartTextMarker();
    }
    return true;
}

static bool IsBrowserAddressBarRole(CFStringRef role, bool inWebContent) {
    if (!role || inWebContent) return false;
    return CFStringCompare(role, kAXTextFieldRole, 0) == kCFCompareEqualTo ||
           CFStringCompare(role, kAXComboBoxRole, 0) == kCFCompareEqualTo;
}

static NSString* SpotlightBundleIDForSlot(int slot) {
    if (slot == kSpotlightSlotCampo) return @"com.apple.campo";
    if (slot == kSpotlightSlotClassic) return @"com.apple.Spotlight";
    return nil;
}

static int SpotlightSlotIndexForBundleID(NSString* bundleId) {
    if (bundleId.length == 0) return -1;
    if ([bundleId isEqualToString:@"com.apple.campo"]) return kSpotlightSlotCampo;
    if ([bundleId isEqualToString:@"com.apple.Spotlight"]) return kSpotlightSlotClassic;
    return -1;
}

static bool IsSpotlightBundleID(NSString* bundleId) {
    return SpotlightSlotIndexForBundleID(bundleId) >= 0;
}

static bool IsTrackedSpotlightPid(pid_t pid) {
    if (pid <= 0) return false;
    for (int s = 0; s < kSpotlightSlotCount; s++) {
        if (_spotlightSlots[s].pid.load() == pid) return true;
    }
    return false;
}

static bool IsSpotlightTextInputRole(CFStringRef role) {
    if (!role) return false;
    return CFStringCompare(role, kAXTextFieldRole, 0) == kCFCompareEqualTo ||
           CFStringCompare(role, kAXTextAreaRole, 0) == kCFCompareEqualTo ||
           CFStringCompare(role, kAXComboBoxRole, 0) == kCFCompareEqualTo;
}

struct FocusAXResult {
    bool isAddressBar = false;
    bool isSpotlight = false;
    bool isSpotlightTextField = false;
    pid_t spotlightPid = 0;
};

static void PostLanguageNotificationOnly(void);
static void AttachSpotlightObserverIfRunning(void);
static void RefreshFocusAccessibilityState(void);
static void RefreshFocusAccessibilityStateDelayed(int64_t delayMs);

static bool ResolveTargetPidIsSpotlight(pid_t targetPid) {
    if (targetPid <= 0) return false;
    if (IsTrackedSpotlightPid(targetPid)) return true;
    if (targetPid == _lastKnownNonSpotlightTargetPid) return false;
    NSRunningApplication* app = [NSRunningApplication runningApplicationWithProcessIdentifier:targetPid];
    int slot = SpotlightSlotIndexForBundleID(app ? app.bundleIdentifier : nil);
    if (slot >= 0) {
        _spotlightSlots[slot].pid.store(targetPid);
        dispatch_async(dispatch_get_main_queue(), ^{
            AttachSpotlightObserverIfRunning();
        });
        return true;
    }
    _lastKnownNonSpotlightTargetPid = targetPid;
    return false;
}

static bool IsWindowListPanelOnScreenForPids(const pid_t* pids, int pidCount, pid_t* outPid) {
    if (outPid) *outPid = 0;
    if (_testSpotlightOnScreenOverride == 0) return false;
    if (_testSpotlightOnScreenOverride == 1) {
        pid_t active = _activeSpotlightPid.load();
        for (int i = 0; i < pidCount; i++) {
            if (pids[i] > 0 && pids[i] == active) {
                if (outPid) *outPid = pids[i];
                return true;
            }
        }
        for (int i = 0; i < pidCount; i++) {
            if (pids[i] > 0) {
                if (outPid) *outPid = pids[i];
                return true;
            }
        }
        return false;
    }

    bool hasAnyValidPid = false;
    for (int i = 0; i < pidCount; i++) {
        if (pids[i] > 0) {
            hasAnyValidPid = true;
            break;
        }
    }
    if (!hasAnyValidPid) return false;

    CFArrayRef wins = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
                                                 kCGNullWindowID);
    if (!wins) return false;

    bool found = false;
    CFIndex count = CFArrayGetCount(wins);
    for (CFIndex i = 0; i < count; i++) {
        CFDictionaryRef info = (CFDictionaryRef)CFArrayGetValueAtIndex(wins, i);
        if (!info || CFGetTypeID(info) != CFDictionaryGetTypeID()) continue;

        NSDictionary* dict = (__bridge NSDictionary*)info;
        NSNumber* ownerPidNum = dict[(__bridge NSString*)kCGWindowOwnerPID];
        if (!ownerPidNum) continue;
        pid_t ownerPid = (pid_t)ownerPidNum.intValue;
        bool pidMatch = false;
        for (int p = 0; p < pidCount; p++) {
            if (pids[p] > 0 && ownerPid == pids[p]) {
                pidMatch = true;
                break;
            }
        }
        if (!pidMatch) continue;

        NSNumber* alphaNum = dict[(__bridge NSString*)kCGWindowAlpha];
        if (alphaNum && alphaNum.doubleValue <= 0.01) continue;

        NSNumber* layerNum = dict[(__bridge NSString*)kCGWindowLayer];
        int layer = layerNum ? layerNum.intValue : 0;
        if (layer <= 0 || layer == 25) continue;

        NSDictionary* boundsDict = dict[(__bridge NSString*)kCGWindowBounds];
        CGRect bounds = CGRectZero;
        if (boundsDict && CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)boundsDict, &bounds)) {
            if (bounds.size.width >= 200.0 && bounds.size.height >= 40.0) {
                if (outPid) *outPid = ownerPid;
                found = true;
                break;
            }
        }
    }
    CFRelease(wins);
    return found;
}

static bool IsSpotlightPanelOnScreen(pid_t pid) {
    return IsWindowListPanelOnScreenForPids(&pid, 1, nullptr);
}

static bool IsAnySpotlightPanelOnScreen(pid_t* outPid = nullptr) {
    pid_t pids[kSpotlightSlotCount];
    for (int s = 0; s < kSpotlightSlotCount; s++) {
        pids[s] = _spotlightSlots[s].pid.load();
    }
    return IsWindowListPanelOnScreenForPids(pids, kSpotlightSlotCount, outPid);
}

static void SyncWordFromUTF16NSString(NSString* prefix, bool capsLock) {
    NSString* nfcPrefix = [prefix precomposedStringWithCanonicalMapping] ?: @"";
    NSCharacterSet* alnum = [NSCharacterSet alphanumericCharacterSet];
    NSUInteger wordStart = nfcPrefix.length;
    while (wordStart > 0) {
        unichar c = [nfcPrefix characterAtIndex:wordStart - 1];
        if (![alnum characterIsMember:c]) break;
        wordStart--;
    }
    bool wordStartOk = (wordStart == 0);
    if (!wordStartOk) {
        unichar prevCh = [nfcPrefix characterAtIndex:wordStart - 1];
        wordStartOk = [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:prevCh] ||
                      prevCh == '(' || prevCh == '[' || prevCh == '{' || prevCh == '"' || prevCh == '\'';
    }
    NSString* word = [nfcPrefix substringFromIndex:wordStart];
    if (word.length == 0) {
        vKeySyncCurrentWordFromUTF16(nullptr, 0, capsLock, wordStartOk);
        return;
    }
    if (word.length >= MAX_BUFF) {
        vKeySyncCurrentWordFromUTF16(nullptr, 0, capsLock, false);
        return;
    }
    UniChar buf[MAX_BUFF];
    [word getCharacters:buf range:NSMakeRange(0, word.length)];
    vKeySyncCurrentWordFromUTF16(buf, (int)word.length, capsLock, wordStartOk);
}

static void SyncSpotlightWordFromAX(void) {
#if defined(DEBUG) || defined(TESTING)
    if (_hasTestSpotlightTextBeforeCaretOverride) {
        SyncWordFromUTF16NSString(_testSpotlightTextBeforeCaretOverride ?: @"",
                                  (_flag & kCGEventFlagMaskAlphaShift) != 0);
        return;
    }
#endif
    AXUIElementRef focused = NULL;
    pid_t activeSpotPid = _activeSpotlightPid.load();
    if (activeSpotPid > 0) {
        AXUIElementRef spotAppEl = AXUIElementCreateApplication(activeSpotPid);
        if (spotAppEl) {
            AXUIElementSetMessagingTimeout(spotAppEl, 0.03f);
            if (AXUIElementCopyAttributeValue(spotAppEl, kAXFocusedUIElementAttribute, (CFTypeRef*)&focused) != kAXErrorSuccess) {
                if (focused) {
                    CFRelease(focused);
                    focused = NULL;
                }
            }
            CFRelease(spotAppEl);
        }
    }
    if (!focused) {
        AXUIElementRef systemWide = AXUIElementCreateSystemWide();
        if (systemWide) {
            AXUIElementSetMessagingTimeout(systemWide, 0.03f);
            AXUIElementRef sysFocused = NULL;
            if (AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute, (CFTypeRef*)&sysFocused) == kAXErrorSuccess && sysFocused) {
                pid_t fpid = 0;
                if (AXUIElementGetPid(sysFocused, &fpid) == kAXErrorSuccess && IsTrackedSpotlightPid(fpid)) {
                    focused = sysFocused;
                    sysFocused = NULL;
                }
                if (sysFocused) CFRelease(sysFocused);
            }
            CFRelease(systemWide);
        }
    }
    if (!focused) return;

    AXUIElementSetMessagingTimeout(focused, 0.03f);
    CFTypeRef valRef = NULL;
    if (AXUIElementCopyAttributeValue(focused, kAXValueAttribute, &valRef) == kAXErrorSuccess && valRef) {
        if (CFGetTypeID(valRef) == CFStringGetTypeID()) {
            NSString* fullText = (__bridge NSString*)valRef;
            NSUInteger caret = fullText.length;
            CFTypeRef rangeRef = NULL;
            if (AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute, &rangeRef) == kAXErrorSuccess && rangeRef) {
                CFRange r = CFRangeMake(0, 0);
                if (CFGetTypeID(rangeRef) == AXValueGetTypeID() &&
                    AXValueGetValue((AXValueRef)rangeRef, kAXValueTypeCFRange, &r) &&
                    r.location >= 0 && (NSUInteger)r.location <= fullText.length) {
                    caret = (NSUInteger)r.location;
                }
                CFRelease(rangeRef);
            }
            NSString* rawPrefix = [fullText substringToIndex:caret];
            SyncWordFromUTF16NSString(rawPrefix, (_flag & kCGEventFlagMaskAlphaShift) != 0);
        }
        CFRelease(valRef);
    }
    CFRelease(focused);
}

static FocusAXResult InspectFocusedAccessibilityContext(void) {
    FocusAXResult out;
    pid_t systemFocusedPid = 0;

    AXUIElementRef systemWide = AXUIElementCreateSystemWide();
    if (systemWide) {
        AXUIElementSetMessagingTimeout(systemWide, 0.15f);
        AXUIElementRef focused = NULL;
        if (AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute, (CFTypeRef*)&focused) == kAXErrorSuccess && focused) {
            AXUIElementSetMessagingTimeout(focused, 0.15f);
            pid_t focusedPid = 0;
            if (AXUIElementGetPid(focused, &focusedPid) == kAXErrorSuccess && focusedPid > 0) {
                systemFocusedPid = focusedPid;
                if (IsTrackedSpotlightPid(focusedPid)) {
                    out.isSpotlight = true;
                    out.spotlightPid = focusedPid;
                    out.isSpotlightTextField = true;
                } else {
                    NSRunningApplication* app = [NSRunningApplication runningApplicationWithProcessIdentifier:focusedPid];
                    int slot = SpotlightSlotIndexForBundleID(app ? app.bundleIdentifier : nil);
                    if (slot >= 0) {
                        out.isSpotlight = true;
                        out.spotlightPid = focusedPid;
                        out.isSpotlightTextField = true;
                        _spotlightSlots[slot].pid.store(focusedPid);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            AttachSpotlightObserverIfRunning();
                        });
                    }
                }
            }
            CFTypeRef role = NULL;
            if (AXUIElementCopyAttributeValue(focused, kAXRoleAttribute, &role) == kAXErrorSuccess && role) {
                if (CFGetTypeID(role) == CFStringGetTypeID()) {
                    CFStringRef roleStr = (CFStringRef)role;
                    if (out.isSpotlight) {
                        out.isSpotlightTextField = IsSpotlightTextInputRole(roleStr);
                    } else if (_isFrontAppBrowser.load()) {
                        out.isAddressBar = IsBrowserAddressBarRole(roleStr, IsAXWebContentElement(focused));
                    }
                }
                CFRelease(role);
            }
            CFRelease(focused);
        }
        CFRelease(systemWide);
    }

    if (out.isSpotlight) {
        return out;
    }

    if (_testSpotlightOnScreenOverride != 0) {
        bool otherAppFocused = (systemFocusedPid > 0);
        pid_t candidates[kSpotlightSlotCount + 1];
        int candCount = 0;
        pid_t activePid = _activeSpotlightPid.load();
        if (activePid > 0 && IsTrackedSpotlightPid(activePid)) {
            candidates[candCount++] = activePid;
        }
        for (int s = 0; s < kSpotlightSlotCount; s++) {
            pid_t spid = _spotlightSlots[s].pid.load();
            if (spid <= 0) continue;
            bool dup = false;
            for (int j = 0; j < candCount; j++) {
                if (candidates[j] == spid) {
                    dup = true;
                    break;
                }
            }
            if (!dup) candidates[candCount++] = spid;
        }

        for (int c = 0; c < candCount; c++) {
            pid_t knownSpotlightPid = candidates[c];
            AXUIElementRef spotAppEl = AXUIElementCreateApplication(knownSpotlightPid);
            if (!spotAppEl) continue;
            AXUIElementSetMessagingTimeout(spotAppEl, 0.15f);
            bool candSpot = false;
            bool candTextField = false;
            AXUIElementRef spotFocused = NULL;
            if (AXUIElementCopyAttributeValue(spotAppEl, kAXFocusedUIElementAttribute, (CFTypeRef*)&spotFocused) == kAXErrorSuccess && spotFocused) {
                candSpot = true;
                candTextField = true;
                AXUIElementSetMessagingTimeout(spotFocused, 0.15f);
                CFTypeRef role = NULL;
                if (AXUIElementCopyAttributeValue(spotFocused, kAXRoleAttribute, &role) == kAXErrorSuccess && role) {
                    if (CFGetTypeID(role) == CFStringGetTypeID()) {
                        candTextField = IsSpotlightTextInputRole((CFStringRef)role);
                    }
                    CFRelease(role);
                }
                CFRelease(spotFocused);
            } else {
                AXUIElementRef spotWin = NULL;
                if (AXUIElementCopyAttributeValue(spotAppEl, kAXFocusedWindowAttribute, (CFTypeRef*)&spotWin) == kAXErrorSuccess && spotWin) {
                    candSpot = true;
                    candTextField = true;
                    CFRelease(spotWin);
                }
            }
            CFRelease(spotAppEl);
            if (candSpot && (!otherAppFocused || IsSpotlightPanelOnScreen(knownSpotlightPid))) {
                out.isSpotlight = true;
                out.spotlightPid = knownSpotlightPid;
                out.isSpotlightTextField = candTextField;
                out.isAddressBar = false;
                return out;
            }
        }
    }

    pid_t onscreenPid = 0;
    if (IsAnySpotlightPanelOnScreen(&onscreenPid)) {
        out.isSpotlight = true;
        out.spotlightPid = onscreenPid;
        out.isSpotlightTextField = true;
        out.isAddressBar = false;
    }
    return out;
}

static int SystemPreferredSpotlightLanguage(void) {
    if (_testSystemLanguageOverride == 0 || _testSystemLanguageOverride == 1) {
        return _testSystemLanguageOverride;
    }
    id raw = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("AppleLanguages"), kCFPreferencesAnyApplication));
    NSArray* langs = [raw isKindOfClass:[NSArray class]] ? (NSArray*)raw : [NSLocale preferredLanguages];
    for (id item in langs) {
        if ([item isKindOfClass:[NSString class]] && ((NSString*)item).length > 0) {
            NSString* lower = ((NSString*)item).lowercaseString;
            if ([lower isEqualToString:@"vi"] || [lower hasPrefix:@"vi-"] || [lower hasPrefix:@"vi_"]) {
                return 1;
            }
            return 0;
        }
    }
    return 0;
}

static void SetSpotlightFocused(bool focused, bool isTextField) {
    _cachedIsSpotlightTextField.store(focused && isTextField);
    if (focused == _spotlightFocused.load()) return;

    _spotlightFocused.store(focused);
    ResetEngineSession();

    if (focused) {
        int desired = (vSpotlightMode == 2) ? 1 : ((vSpotlightMode == 1) ? 0 : SystemPreferredSpotlightLanguage());
        _spotlightSavedLang = vLanguage;
        _spotlightOverrideActive = true;
        if (vLanguage != desired) {
            vLanguage = desired;
            PostLanguageNotificationOnly();
        }
    } else if (_spotlightOverrideActive) {
        _spotlightOverrideActive = false;
        if (vLanguage != _spotlightSavedLang) {
            vLanguage = _spotlightSavedLang;
            PostLanguageNotificationOnly();
        }
    }
}

static void RefreshFocusAccessibilityState(void) {
    uint64_t gen = ++_axGen;
    if (!_eventTap && !_proxy) return;
    dispatch_async(AXFocusQueue(), ^{
        @autoreleasepool {
            FocusAXResult result = InspectFocusedAccessibilityContext();
            if (_axGen.load() != gen) return;
            if (result.isSpotlight && result.spotlightPid > 0) {
                _activeSpotlightPid.store(result.spotlightPid);
            }
            _cachedIsAddressBar.store(_isFrontAppBrowser.load() && !result.isSpotlight && result.isAddressBar);
            _cachedIsSpotlightTextField.store(result.isSpotlight && result.isSpotlightTextField);
            if (result.isSpotlight != _spotlightFocused.load()) {
                bool spot = result.isSpotlight;
                bool tf = result.isSpotlightTextField;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (_axGen.load() == gen) {
                        SetSpotlightFocused(spot, tf);
                    }
                });
            }
        }
    });
}

static void RefreshFocusAccessibilityStateDelayed(int64_t delayMs) {
    uint64_t scheduledGen = _axGen.load();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delayMs * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (_axGen.load() == scheduledGen) {
            RefreshFocusAccessibilityState();
        }
    });
}

static void ScheduleSpotlightDismissRecheck(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 320 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (_eventTap && _spotlightFocused.load()) {
            RefreshFocusAccessibilityState();
        }
    });
}

enum DeleteStrategy {
    DeleteDirect = 0,
    DeleteAfterEmptyChar = 1,
    DeleteSpotlightCompletionSafe = 2,
};

#if defined(DEBUG) || defined(TESTING)
static bool _captureSyntheticEvents = false;
static NSMutableArray<NSString*>* _capturedSyntheticEvents = nil;

static void RecordCapturedEvent(NSString* entry) {
    if (!_captureSyntheticEvents || !entry) return;
    if (!_capturedSyntheticEvents) {
        _capturedSyntheticEvents = [[NSMutableArray alloc] init];
    }
    [_capturedSyntheticEvents addObject:entry];
}
#endif

static bool IsBrowserAddressBar(void) {
    return _isFrontAppBrowser.load() && _cachedIsAddressBar.load();
}

static bool ShouldUseSpotlightCompletionDelete(void) {
    return _spotlightFocused.load();
}

static bool ShouldUseAutocompleteWorkaround(void) {
    return IsBrowserAddressBar();
}

static DeleteStrategy CurrentDeleteStrategy(void) {
    if (ShouldUseSpotlightCompletionDelete()) return DeleteSpotlightCompletionSafe;
    if (ShouldUseAutocompleteWorkaround()) return DeleteAfterEmptyChar;
    return DeleteDirect;
}

#define SYNTHETIC_DEVICE_FLAGS_MASK ((CGEventFlags)0x0000FFFFULL)
#define SYNTHETIC_STRIP_FLAGS \
    (SYNTHETIC_DEVICE_FLAGS_MASK | MODIFIER_FLAGS | kCGEventFlagMaskAlphaShift | \
     kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad | kCGEventFlagMaskHelp | \
     (CGEventFlags)NX_ALPHASHIFT_STATELESS_MASK)

// Matches SkyLight's SLSEventFlagForVirtualKeyCode + CGSGetUnicodeForKeyCode intrinsic key flags.
static inline CGEventFlags IntrinsicKeyFlags(CGKeyCode key) {
    switch (key) {
        case 0x7B: case 0x7C: case 0x7D: case 0x7E:
            return kCGEventFlagMaskNumericPad | kCGEventFlagMaskSecondaryFn;
        case 0x72:
            return kCGEventFlagMaskHelp | kCGEventFlagMaskSecondaryFn;
        case 0x41: case 0x43: case 0x45: case 0x4B: case 0x4C: case 0x4E:
        case 0x51: case 0x52: case 0x53: case 0x54: case 0x55:
        case 0x56: case 0x57: case 0x58: case 0x59: case 0x5B: case 0x5C:
            return kCGEventFlagMaskNumericPad;
        case 0x40: case 0x47: case 0x4F: case 0x50:
        case 0x60: case 0x61: case 0x62: case 0x63: case 0x64: case 0x65:
        case 0x67: case 0x69: case 0x6A: case 0x6B: case 0x6D: case 0x6F:
        case 0x71: case 0x73: case 0x74: case 0x75: case 0x76: case 0x77:
        case 0x78: case 0x79: case 0x7A:
        case 0x81: case 0x82: case 0x83: case 0x90: case 0x91: case 0xA0:
        case 0xB0: case 0xB1: case 0xB2:
            return kCGEventFlagMaskSecondaryFn;
        default:
            return 0;
    }
}

static inline CGEventFlags ExtractWantedUserModifiers(CGEventFlags flags) {
    CGEventFlags out = flags & (MODIFIER_FLAGS | kCGEventFlagMaskAlphaShift | kCGEventFlagMaskSecondaryFn);
    if (flags & kCGEventFlagMaskControl) {
        out |= flags & (CGEventFlags)(NX_DEVICELCTLKEYMASK | NX_DEVICERCTLKEYMASK);
    }
    if (flags & kCGEventFlagMaskShift) {
        out |= flags & (CGEventFlags)(NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK);
    }
    if (flags & kCGEventFlagMaskCommand) {
        out |= flags & (CGEventFlags)(NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK);
    }
    if (flags & kCGEventFlagMaskAlternate) {
        out |= flags & (CGEventFlags)(NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK);
    }
    if (flags & kCGEventFlagMaskAlphaShift) {
        out |= flags & (CGEventFlags)(NX_ALPHASHIFT_STATELESS_MASK | NX_DEVICE_ALPHASHIFT_STATELESS_MASK);
    }
    return out;
}

static inline CGEventFlags SanitizedSyntheticFlags(CGEventRef ev, CGKeyCode key, CGEventFlags wantedUserMods) {
    // Preserve SkyLight's synthetic bit (0x20000000); omit 0x100 (AppKit exposes it in NSEvent.modifierFlags).
    return (CGEventGetFlags(ev) & ~SYNTHETIC_STRIP_FLAGS) | IntrinsicKeyFlags(key) | wantedUserMods;
}

static void PostText(const UniChar* text, int count) {
    if (!text || count <= 0) return;
    CGKeyCode postKey = PickPostTextVirtualKey();
#if defined(DEBUG) || defined(TESTING)
    _lastPostTextKeyCode = postKey;
    if (_captureSyntheticEvents) {
        NSString* s = [[NSString alloc] initWithCharacters:text length:(NSUInteger)count];
        RecordCapturedEvent([NSString stringWithFormat:@"TEXT:%@", s ?: @""]);
    }
    if (!_proxy && !_captureSyntheticEvents) return;
#else
    if (!_proxy) return;
#endif
    for (int start = 0; start < count; start += 16) {
        int n = MIN(16, count - start);
        CGEventRef down = CGEventCreateKeyboardEvent(myEventSource, postKey, true);
        CGEventRef up = CGEventCreateKeyboardEvent(myEventSource, postKey, false);
        if (!down || !up) {
            if (down) CFRelease(down);
            if (up) CFRelease(up);
            break;
        }
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, NEVIKEY_EVENT_TAG);
        CGEventSetIntegerValueField(up, kCGEventSourceUserData, NEVIKEY_EVENT_TAG);
#if defined(DEBUG) || defined(TESTING)
        if (_testDirtyEventFlags != 0) {
            CGEventSetFlags(down, CGEventGetFlags(down) | _testDirtyEventFlags);
            CGEventSetFlags(up, CGEventGetFlags(up) | _testDirtyEventFlags);
        }
#endif
        CGEventFlags downFlags = SanitizedSyntheticFlags(down, postKey, 0);
        CGEventFlags upFlags = SanitizedSyntheticFlags(up, postKey, 0);
        CGEventSetFlags(down, downFlags);
        CGEventSetFlags(up, upFlags);
        CGEventKeyboardSetUnicodeString(down, n, text + start);
        CGEventKeyboardSetUnicodeString(up, n, text + start);
#if defined(DEBUG) || defined(TESTING)
        _lastPostTextDownFlags = CGEventGetFlags(down);
        _lastPostTextUpFlags = CGEventGetFlags(up);
#endif
        if (_proxy) {
            CGEventTapPostEvent(_proxy, down);
            CGEventTapPostEvent(_proxy, up);
        }
        CFRelease(down);
        CFRelease(up);
    }
}

static void SendKeyCode(CGKeyCode key, CGEventFlags flags) {
#if defined(DEBUG) || defined(TESTING)
    if (!_proxy && !_captureSyntheticEvents) return;
#else
    if (!_proxy) return;
#endif
    CGEventRef down = CGEventCreateKeyboardEvent(myEventSource, key, true);
    CGEventRef up = CGEventCreateKeyboardEvent(myEventSource, key, false);
    if (!down || !up) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return;
    }
    CGEventSetIntegerValueField(down, kCGEventSourceUserData, NEVIKEY_EVENT_TAG);
    CGEventSetIntegerValueField(up, kCGEventSourceUserData, NEVIKEY_EVENT_TAG);
#if defined(DEBUG) || defined(TESTING)
    if (_testDirtyEventFlags != 0) {
        CGEventSetFlags(down, CGEventGetFlags(down) | _testDirtyEventFlags);
        CGEventSetFlags(up, CGEventGetFlags(up) | _testDirtyEventFlags);
    }
#endif
    CGEventFlags wantedMods = ExtractWantedUserModifiers(flags);
    CGEventFlags downFlags = SanitizedSyntheticFlags(down, key, wantedMods);
    CGEventFlags upFlags = SanitizedSyntheticFlags(up, key, wantedMods);
    CGEventSetFlags(down, downFlags);
    CGEventSetFlags(up, upFlags);
#if defined(DEBUG) || defined(TESTING)
    _lastSendKeyCode = key;
    _lastSendKeyDownFlags = CGEventGetFlags(down);
    _lastSendKeyUpFlags = CGEventGetFlags(up);
#endif
    if (_proxy) {
        CGEventTapPostEvent(_proxy, down);
        CGEventTapPostEvent(_proxy, up);
    }
    CFRelease(down);
    CFRelease(up);
}

static void SendNavigationKey(CGKeyCode key) {
    if (!_proxy
#if defined(DEBUG) || defined(TESTING)
        && !_captureSyntheticEvents
#endif
    ) return;
    CGEventRef down = CGEventCreateKeyboardEvent(myEventSource, key, true);
    CGEventRef up = CGEventCreateKeyboardEvent(myEventSource, key, false);
    if (!down || !up) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return;
    }
    CGEventSetIntegerValueField(down, kCGEventSourceUserData, NEVIKEY_EVENT_TAG);
    CGEventSetIntegerValueField(up, kCGEventSourceUserData, NEVIKEY_EVENT_TAG);
#if defined(DEBUG) || defined(TESTING)
    if (_testDirtyEventFlags != 0) {
        CGEventSetFlags(down, CGEventGetFlags(down) | _testDirtyEventFlags);
        CGEventSetFlags(up, CGEventGetFlags(up) | _testDirtyEventFlags);
    }
#endif
    CGEventFlags downFlags = SanitizedSyntheticFlags(down, key, 0);
    CGEventFlags upFlags = SanitizedSyntheticFlags(up, key, 0);
    CGEventSetFlags(down, downFlags);
    CGEventSetFlags(up, upFlags);
#if defined(DEBUG) || defined(TESTING)
    _prevSendNavKeyCode = _lastSendNavKeyCode;
    _prevSendNavDownFlags = _lastSendNavDownFlags;
    _prevSendNavUpFlags = _lastSendNavUpFlags;
    _lastSendNavKeyCode = key;
    _lastSendNavDownFlags = CGEventGetFlags(down);
    _lastSendNavUpFlags = CGEventGetFlags(up);
    if (_captureSyntheticEvents) {
        NSString* tag = (key == KEY_LEFT) ? @"LEFT" : ((key == (CGKeyCode)kVK_ForwardDelete) ? @"FWDDEL" : [NSString stringWithFormat:@"NAV%u", (unsigned)key]);
        RecordCapturedEvent([NSString stringWithFormat:@"%@:%llu", tag, (unsigned long long)(_lastSendNavDownFlags & MODIFIER_FLAGS)]);
    }
#endif
    if (_proxy) {
        CGEventTapPostEvent(_proxy, down);
        CGEventTapPostEvent(_proxy, up);
    }
    CFRelease(down);
    CFRelease(up);
}

static void EmitEmptyCharacter(void) {
    UniChar c = 0x202F;
    PostText(&c, 1);
}

static void SendBackspace(void) {
#if defined(DEBUG) || defined(TESTING)
    RecordCapturedEvent(@"BS");
#endif
    SendKeyCode(KEY_DELETE, 0);
}

static int ComputeBackspaceCountForOutput(bool addressBar, int extCode, int rawBackspaceCount, bool* outEmitEmpty) {
    if (rawBackspaceCount <= 0 || rawBackspaceCount > MAX_BUFF) {
        if (outEmitEmpty) *outEmitEmpty = false;
        return 0;
    }
    bool emitEmpty = addressBar && extCode != 4 && rawBackspaceCount < MAX_BUFF - 1;
    if (outEmitEmpty) *outEmitEmpty = emitEmpty;
    return rawBackspaceCount + (emitEmpty ? 1 : 0);
}

static Uint16 BreakCharForCurrentKey(void) {
    if (_keycode == KEY_SPACE) return ' ';
    bool caps = (_flag & kCGEventFlagMaskShift) || ((_flag & kCGEventFlagMaskAlphaShift) && IsLetterKey(_keycode));
    return keyCodeToCharacter(_keycode | (caps ? CAPS_MASK : 0));
}

static void SendNewCharString(void) {
    UniChar text[MAX_BUFF + 2];
    int n = 0;
    for (int k = pData->newCharCount - 1; k >= 0 && n < MAX_BUFF; k--) {
        UniChar u = CharacterOf(pData->charData[k]);
        if (u != 0) text[n++] = u;
    }
    bool sendControlKey = false;
    if (pData->code == vRestore || pData->code == vRestoreAndStartNewSession) {
        Uint16 ch = BreakCharForCurrentKey();
        if (ch != 0) text[n++] = ch;
        else sendControlKey = true;
    }
    if (pData->code == vRestoreAndStartNewSession) startNewSession();
    if (n > 0) PostText(text, n);
    if (sendControlKey) SendKeyCode(_keycode, _flag);
}

static void DeleteCharacters(int rawCount, int extCode) {
    if (rawCount <= 0 || rawCount > MAX_BUFF) return;
    switch (CurrentDeleteStrategy()) {
        case DeleteSpotlightCompletionSafe: {
            // SpotlightUIInternal.DeleteHandlingTextView swallows the first delete* call when
            // completionView.completion != nil, and U+202F does not clear completion synchronously.
            // moveLeft: synchronously clears completion and moves left by 1; kVK_ForwardDelete
            // then deletes that character with completion already nil, followed by (rawCount - 1) Backspaces.
            SendNavigationKey(KEY_LEFT);
            SendNavigationKey((CGKeyCode)kVK_ForwardDelete);
            for (int i = 1; i < rawCount; i++) {
                SendBackspace();
            }
            break;
        }
        case DeleteAfterEmptyChar: {
            bool emitEmpty = false;
            int count = ComputeBackspaceCountForOutput(true, extCode, rawCount, &emitEmpty);
            if (emitEmpty) EmitEmptyCharacter();
            for (int i = 0; i < count; i++) {
                SendBackspace();
            }
            break;
        }
        case DeleteDirect:
        default:
            for (int i = 0; i < rawCount; i++) {
                SendBackspace();
            }
            break;
    }
}

static void SendEngineOutput(void) {
    DeleteCharacters((int)pData->backspaceCount, pData->extCode);
    SendNewCharString();
}

static void SaveSmartSwitchKeyData(void) {
    _smartSwitchModified = YES;
    if (_smartSwitchSavePending) return;
    _smartSwitchSavePending = true;
    dispatch_async(dispatch_get_main_queue(), ^{
        _smartSwitchSavePending = false;
        std::vector<Byte> outData;
        getSmartSwitchKeySaveData(outData);
        NSData* data = [NSData dataWithBytes:outData.data() length:outData.size()];
        [[NSUserDefaults standardUserDefaults] setObject:data forKey:@"smartSwitchKey"];
    });
}

static void VKLanguageChanged(BOOL rememberForContext);

static void OnInputMethodChanged(void) {
    ResetDoubleWord();
    if (vUseSmartSwitchKey) {
        NevikeyAppContext::QueryFrontMostApp();
        NevikeyAppContext::UpdateFrontExcluded();
        auto& st = NevikeyAppContext::CurrentState();
        _isFrontAppBrowser.store(st.isBrowser);
        if (!st.isBrowser) _cachedIsAddressBar.store(false);
        if (st.excluded || !NevikeyAppContext::HasSmartSwitchContext()) return;
        const char* utf8 = st.bundleId.UTF8String;
        if (!utf8 || utf8[0] == '\0') return;
        setAppInputMethodStatus(utf8, vLanguage);
        SaveSmartSwitchKeyData();
    }
}

static void ApplySmartSwitch(void) {
    if (!NevikeyAppContext::HasSmartSwitchContext()) return;
    const char* utf8 = NevikeyAppContext::CurrentState().bundleId.UTF8String;
    if (!utf8 || utf8[0] == '\0') return;
    std::string appKey(utf8);
    int lang = getAppInputMethodStatus(appKey, vLanguage);
    if (lang == -1) {
        SaveSmartSwitchKeyData();
    } else if ((lang & 0x01) != vLanguage) {
        vLanguage = lang & 0x01;
        [[NSUserDefaults standardUserDefaults] setInteger:vLanguage forKey:@"InputMethod"];
        VKLanguageChanged(NO);
        ResetEngineSession();
    }
}

static void PostLanguageNotificationOnly(void) {
    void (^post)(void) = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:NevikeyLanguageDidChangeNotification object:nil];
    };
    if ([NSThread isMainThread]) post();
    else dispatch_async(dispatch_get_main_queue(), post);
}

static void VKLanguageChanged(BOOL rememberForContext) {
    if (rememberForContext) {
        [[NSUserDefaults standardUserDefaults] setInteger:vLanguage forKey:@"InputMethod"];
        OnInputMethodChanged();
    }
    PostLanguageNotificationOnly();
}

static void VKPostRunningDidChange(void) {
    void (^post)(void) = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:NevikeyRunningDidChangeNotification object:nil];
    };
    if ([NSThread isMainThread]) post();
    else dispatch_async(dispatch_get_main_queue(), post);
}

static void RememberAutoFix(int correctedCount) {
    _autoFixUndo.active = false;
    if (vAutoSwitchUndoCount <= 0 || correctedCount <= 0) return;
    for (int x = 0; x < vAutoSwitchUndoCount; x++) {
        if ((vAutoSwitchUndoData[x] & 0xFFFF) == KEY_SPACE && !(vAutoSwitchUndoData[x] & CHAR_CODE_MASK)) return;
    }
    Uint16 breakChar = BreakCharForCurrentKey();
    if (breakChar == 0) return;
    int n = 0;
    for (int x = 0; x < vAutoSwitchUndoCount && n < MAX_BUFF; x++) {
        UniChar c = CharacterOf(vAutoSwitchUndoData[x]);
        if (c == 0) return;
        _autoFixUndo.text[n++] = c;
    }
    _autoFixUndo.textCount = n;
    _autoFixUndo.removeCount = correctedCount + 1;
    _autoFixUndo.language = vLanguage;
    _autoFixUndo.active = true;
}

static bool UndoAutoFixWithBackspace(void) {
    if (!_autoFixUndo.active || _autoFixUndo.removeCount <= 0) return false;
    _autoFixUndo.active = false;
    DeleteCharacters(_autoFixUndo.removeCount, 0);
    PostText(_autoFixUndo.text, _autoFixUndo.textCount);
    if (vLanguage != _autoFixUndo.language) {
        vLanguage = _autoFixUndo.language;
        VKLanguageChanged(NO);
    }
    ResetDoubleWord();
    if (vLanguage == 1 && _autoFixUndo.textCount > 0) {
        NSString* restored = [[NSString alloc] initWithCharacters:_autoFixUndo.text length:(NSUInteger)_autoFixUndo.textCount];
        SyncWordFromUTF16NSString(restored, (_flag & kCGEventFlagMaskAlphaShift) != 0);
    } else {
        startNewSession();
    }
    return true;
}

static void ApplyAutoSwitchToEnglish(int correctedCount, bool atWordBreak) {
    vAutoSwitchRequest = -1;
    if (atWordBreak) {
        RememberAutoFix(correctedCount);
        return;
    }
    _autoFixUndo.active = false;
    startNewSession();
    ResetDoubleWord();
    // Stay in V mode; collect remaining letters of this word raw so "mixx" -> "mix", "terible" -> "terrible".
    _enAfterDouble = true;
}

static bool HandleDoubleMarkWordContinuation(void) {
    if ((OTHER_CONTROL_KEY) && !PLAIN_ARROW && !PLAIN_NUMPAD_ENTER) {
        ResetDoubleWord();
        startNewSession();
        return false;
    }
    bool shift = (_flag & kCGEventFlagMaskShift) != 0;
    bool caps = shift || ((_flag & kCGEventFlagMaskAlphaShift) != 0);
    if (IsLetterKey(_keycode)) {
        if (_doubleCount < MAX_BUFF - 2) {
            _doubleKeys[_doubleCount++] = _keycode | (caps ? CAPS_MASK : 0);
        } else {
            ResetDoubleWord();
            startNewSession();
        }
        return false;
    }
    if (_keycode == KEY_DELETE) {
        if (_doubleCount > 0) {
            _doubleCount--;
            return false;
        }
        _enAfterDouble = false;
        if (vAutoSwitchUndoDoubledKeyOnBackspace()) {
            SendEngineOutput();
            return true;
        }
        return false;
    }
    bool wordEnd = _keycode == KEY_SPACE || _keycode == KEY_COMMA || _keycode == KEY_DOT || _keycode == KEY_SEMICOLON ||
                   _keycode == KEY_QUOTE || _keycode == KEY_LEFT_BRACKET || _keycode == KEY_RIGHT_BRACKET ||
                   _keycode == KEY_RETURN || _keycode == KEY_ENTER ||
                   (shift && (_keycode == KEY_SLASH || _keycode == KEY_1 || _keycode == KEY_0 || _keycode == KEY_9));
    bool valid = _doubleValid;
    int count = _doubleCount;
    ResetDoubleWord();
    if (wordEnd && valid && vAutoSwitchFixDoubledKey(_doubleKeys, count)) {
        int correctedCount = pData->newCharCount;
        SendEngineOutput();
        RememberAutoFix(correctedCount);
        startNewSession();
        return true;
    }
    startNewSession();
    return false;
}

static bool CheckHotKey(int hotKeyData, CGEventFlags flags, bool checkKeyCode = true) {
    if ((hotKeyData & 0xFFF) == 0xFE) return false;
    int key = GET_SWITCH_KEY(hotKeyData);
    if ((hotKeyData & 0xF00) == 0 && (!checkKeyCode || !IsAllowedSingleHotKey(key))) return false;
    if (HAS_CONTROL(hotKeyData) ^ GET_BOOL(flags & kCGEventFlagMaskControl)) return false;
    if (HAS_OPTION(hotKeyData) ^ GET_BOOL(flags & kCGEventFlagMaskAlternate)) return false;
    if (HAS_COMMAND(hotKeyData) ^ GET_BOOL(flags & kCGEventFlagMaskCommand)) return false;
    if (HAS_SHIFT(hotKeyData) ^ GET_BOOL(flags & kCGEventFlagMaskShift)) return false;
    if (checkKeyCode && key != _keycode) return false;
    return true;
}

static void SwitchLanguage(void) {
    _autoFixUndo.active = false;
    ResetDoubleWord();
    vLanguage = (vLanguage == 0) ? 1 : 0;
    if (HAS_BEEP(vSwitchKeyStatus)) {
        PlaySwitchSound(vLanguage);
    }
    VKLanguageChanged(_spotlightFocused.load() ? NO : YES);
    vAutoSwitchForget();
    startNewSession();
}

static void RequestNewSession(void) {
    vKeyHandleEvent(vKeyEvent::Mouse, vKeyEventState::MouseDown, 0);
}

static void RefreshInputSourceState(bool notifyIfChanged) {
    bool prev = _otherInputLanguage;
    NevikeyLayoutCompat::UpdateLayoutCompatState(&vPerformLayoutCompat, &_otherInputLanguage);
    if (prev != _otherInputLanguage) {
        ResetEngineSession();
        if (notifyIfChanged) {
            PostLanguageNotificationOnly();
        }
    }
}

static void OnFocusChanged(void) {
    ResetDoubleWord();
    _autoFixUndo.active = false;
    _focusMayHaveChanged = true;
    RefreshFocusAccessibilityState();
}

static void VKLoadSettings(bool loadLanguage) {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    int (^getInt)(NSString*, int) = ^int(NSString* key, int fallback) {
        id v = [d objectForKey:key];
        if (v == nil || ![v respondsToSelector:@selector(intValue)]) return fallback;
        return [v intValue];
    };
    if (loadLanguage) {
        vLanguage = getInt(@"InputMethod", 1) ? 1 : 0;
    }
    vCheckSpelling = getInt(@"Spelling", 1);
    vSetCheckSpelling();
    vRestoreIfWrongSpelling = getInt(@"RestoreIfInvalidWord", 1);
    vTeencode = getInt(@"Teencode", 1);
    vUseModernOrthography = getInt(@"ModernOrthography", 1);
    vUseSmartSwitchKey = getInt(@"UseSmartSwitchKey", 1);
    vAutoSwitchByTyping = getInt(@"AutoSwitchByTyping", 1) ? 1 : 0;
    int spotlightMode = getInt(@"SpotlightLanguageMode", 0);
    vSpotlightMode = (spotlightMode >= 0 && spotlightMode <= 2) ? spotlightMode : 0;

    NevikeyAppContext::UpdateExclusionSet([d arrayForKey:@"ExcludedApps"]);
    NevikeyAppContext::UpdateFrontExcluded();
    bool isBrowser = NevikeyAppContext::CurrentState().isBrowser;
    _isFrontAppBrowser.store(isBrowser);
    if (!isBrowser) _cachedIsAddressBar.store(false);

    int hotkey = getInt(@"SwitchKeyStatus", 0);
    if (hotkey && (hotkey & 0xF00) == 0 && !IsAllowedSingleHotKey(GET_SWITCH_KEY(hotkey))) hotkey = 0;
    vSwitchKeyStatus = hotkey ? hotkey : 0x7A000206; // default ⌥Z
    vResetReplayCache();
    RefreshInputSourceState(false);
}

static void VKLoadSmartSwitchKeyFromDefaults(void) {
    NSData* data = [[NSUserDefaults standardUserDefaults] dataForKey:@"smartSwitchKey"];
    _smartSwitchLoadedNonEmpty = (data != nil && data.length > 2);
    initSmartSwitchKey(data ? (Byte*)data.bytes : nullptr, data ? (int)data.length : 0);

    // Strip any legacy v2 per-site entries (keys containing '|') once
    if (data != nil && data.length >= 2) {
        const Byte* bytes = (const Byte*)data.bytes;
        int size = (int)data.length;
        Uint16 count = 0;
        memcpy(&count, bytes, 2);
        Uint32 cursor = 2;
        bool hasSiteEntry = false;
        for (int i = 0; i < count && cursor < (Uint32)size; i++) {
            Uint8 len = bytes[cursor++];
            if (cursor + len >= (Uint32)size) break;
            std::string key((const char*)bytes + cursor, len);
            cursor += len + 1;
            if (key.find('|') != std::string::npos) {
                hasSiteEntry = true;
                break;
            }
        }
        if (hasSiteEntry) {
            clearPerSiteSmartSwitchKeys();
            SaveSmartSwitchKeyData();
        }
    }
}

static void DetachSpotlightObserverSlot(int slot) {
    if (slot < 0 || slot >= kSpotlightSlotCount) return;
    SpotlightObserverSlot& st = _spotlightSlots[slot];
    pid_t oldPid = st.pid.exchange(0);
    st.observerPid = 0;
    if (st.observer) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(st.observer), kCFRunLoopCommonModes);
        CFRelease(st.observer);
        st.observer = NULL;
    }
    if (st.appElement) {
        CFRelease(st.appElement);
        st.appElement = NULL;
    }
    if (oldPid > 0 && _activeSpotlightPid.load() == oldPid) {
        _activeSpotlightPid.store(0);
    }
}

static void DetachSpotlightObserver(void) {
    for (int s = 0; s < kSpotlightSlotCount; s++) {
        DetachSpotlightObserverSlot(s);
    }
    _lastKnownNonSpotlightTargetPid = 0;
    SetSpotlightFocused(false, false);
}

static void SpotlightAXCallback(AXObserverRef observer, AXUIElementRef element, CFStringRef notification, void* refcon) {
    (void)observer; (void)element; (void)refcon;
    if (!_eventTap) return;
    RefreshFocusAccessibilityState();
    bool checkDismiss = _spotlightFocused.load();
    if (notification && (CFStringCompare(notification, kAXWindowCreatedNotification, 0) == kCFCompareEqualTo ||
                         CFStringCompare(notification, kAXFocusedWindowChangedNotification, 0) == kCFCompareEqualTo ||
                         CFStringCompare(notification, kAXApplicationDeactivatedNotification, 0) == kCFCompareEqualTo ||
                         CFStringCompare(notification, kAXApplicationHiddenNotification, 0) == kCFCompareEqualTo ||
                         CFStringCompare(notification, kAXUIElementDestroyedNotification, 0) == kCFCompareEqualTo)) {
        RefreshFocusAccessibilityStateDelayed(60);
        checkDismiss = true;
    }
    if (checkDismiss) {
        ScheduleSpotlightDismissRecheck();
    }
}

static void AttachSpotlightObserverIfRunning(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ AttachSpotlightObserverIfRunning(); });
        return;
    }
    bool anyRunning = false;
    bool attachedNew = false;
    for (int s = 0; s < kSpotlightSlotCount; s++) {
        NSString* bid = SpotlightBundleIDForSlot(s);
        NSRunningApplication* candidate = [NSRunningApplication runningApplicationsWithBundleIdentifier:bid].firstObject;
        if (!candidate || candidate.terminated || candidate.processIdentifier <= 0) {
            DetachSpotlightObserverSlot(s);
            continue;
        }
        anyRunning = true;
        pid_t pid = candidate.processIdentifier;
        SpotlightObserverSlot& slot = _spotlightSlots[s];
        if (slot.pid.load() == pid && slot.observer != NULL && slot.observerPid == pid) {
            continue;
        }
        DetachSpotlightObserverSlot(s);
        AXObserverRef obs = NULL;
        if (AXObserverCreate(pid, SpotlightAXCallback, &obs) != kAXErrorSuccess || !obs) {
            slot.pid.store(pid);
            continue;
        }
        AXUIElementRef appEl = AXUIElementCreateApplication(pid);
        if (!appEl) {
            CFRelease(obs);
            slot.pid.store(pid);
            continue;
        }
        CFStringRef notifs[] = {
            kAXFocusedWindowChangedNotification,
            kAXFocusedUIElementChangedNotification,
            kAXWindowCreatedNotification,
            kAXUIElementDestroyedNotification,
            kAXApplicationDeactivatedNotification,
            kAXApplicationHiddenNotification,
            kAXMainWindowChangedNotification,
            kAXApplicationActivatedNotification,
        };
        for (CFStringRef notif : notifs) {
            AXObserverAddNotification(obs, appEl, notif, NULL);
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), kCFRunLoopCommonModes);
        slot.observer = obs;
        slot.appElement = appEl;
        slot.observerPid = pid;
        slot.pid.store(pid);
        attachedNew = true;
    }
    if (!anyRunning) {
        SetSpotlightFocused(false, false);
        return;
    }
    if (attachedNew) {
        RefreshFocusAccessibilityState();
        RefreshFocusAccessibilityStateDelayed(150);
    }
}

static void EnsureCoreObservers(void) {
    if (!sInputSourceChangeObserver) {
        id target = [NevikeyCore class];
        NSDistributedNotificationCenter* dnc = [NSDistributedNotificationCenter defaultCenter];
        // Match macOS TextInputMenuAgent: DeliverImmediately so background LSUIElement never coalesces.
        // Source: NSDistributedNotificationCenter.h (NSNotificationSuspensionBehaviorDeliverImmediately)
        [dnc addObserver:target
                selector:@selector(handleInputSourceNotification:)
                    name:(__bridge NSString*)kTISNotifySelectedKeyboardInputSourceChanged
                  object:nil
      suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
        [dnc addObserver:target
                selector:@selector(handleInputSourceNotification:)
                    name:(__bridge NSString*)kTISNotifyEnabledKeyboardInputSourcesChanged
                  object:nil
      suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
        [[NSNotificationCenter defaultCenter]
            addObserver:target
               selector:@selector(handleInputSourceNotification:)
                   name:NSTextInputContextKeyboardSelectionDidChangeNotification
                 object:nil];
        sInputSourceChangeObserver = target;
    }
    if (!sWakeObserver) {
        sWakeObserver = [[[NSWorkspace sharedWorkspace] notificationCenter]
            addObserverForName:NSWorkspaceDidWakeNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification* n) {
                        (void)n;
                        [NevikeyCore reenableEventTap];
                        RefreshInputSourceState(true);
                        AttachSpotlightObserverIfRunning();
                    }];
    }
    NSNotificationCenter* wnc = [[NSWorkspace sharedWorkspace] notificationCenter];
    if (!sSpotlightLaunchObserver) {
        sSpotlightLaunchObserver = [wnc addObserverForName:NSWorkspaceDidLaunchApplicationNotification
                                                    object:nil
                                                     queue:[NSOperationQueue mainQueue]
                                                usingBlock:^(NSNotification* n) {
            NSRunningApplication* app = n.userInfo[NSWorkspaceApplicationKey];
            if (IsSpotlightBundleID(app.bundleIdentifier)) {
                AttachSpotlightObserverIfRunning();
            }
        }];
    }
    if (!sSpotlightTerminateObserver) {
        sSpotlightTerminateObserver = [wnc addObserverForName:NSWorkspaceDidTerminateApplicationNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification* n) {
            NSRunningApplication* app = n.userInfo[NSWorkspaceApplicationKey];
            if (!app) return;
            pid_t termPid = app.processIdentifier;
            if (termPid > 0 && termPid == _lastKnownNonSpotlightTargetPid) {
                _lastKnownNonSpotlightTargetPid = 0;
            }
            int slot = SpotlightSlotIndexForBundleID(app.bundleIdentifier);
            if (slot >= 0) {
                DetachSpotlightObserverSlot(slot);
                if (_spotlightFocused.load() && !IsAnySpotlightPanelOnScreen(nullptr)) {
                    SetSpotlightFocused(false, false);
                } else {
                    RefreshFocusAccessibilityState();
                }
            }
        }];
    }
    if (!sSpotlightHideObserver) {
        sSpotlightHideObserver = [wnc addObserverForName:NSWorkspaceDidHideApplicationNotification
                                                  object:nil
                                                   queue:[NSOperationQueue mainQueue]
                                              usingBlock:^(NSNotification* n) {
            NSRunningApplication* app = n.userInfo[NSWorkspaceApplicationKey];
            if (app && IsSpotlightBundleID(app.bundleIdentifier)) {
                if (app.processIdentifier == _activeSpotlightPid.load() && !IsAnySpotlightPanelOnScreen(nullptr)) {
                    SetSpotlightFocused(false, false);
                } else {
                    RefreshFocusAccessibilityState();
                }
            }
        }];
    }
    AttachSpotlightObserverIfRunning();
}

static void RemoveCoreObservers(void) {
    if (sInputSourceChangeObserver) {
        [[NSDistributedNotificationCenter defaultCenter] removeObserver:sInputSourceChangeObserver];
        [[NSNotificationCenter defaultCenter] removeObserver:sInputSourceChangeObserver
                                                        name:NSTextInputContextKeyboardSelectionDidChangeNotification
                                                      object:nil];
        sInputSourceChangeObserver = nil;
    }
    if (sWakeObserver) {
        [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:sWakeObserver];
        sWakeObserver = nil;
    }
    NSNotificationCenter* wnc = [[NSWorkspace sharedWorkspace] notificationCenter];
    if (sSpotlightLaunchObserver) { [wnc removeObserver:sSpotlightLaunchObserver]; sSpotlightLaunchObserver = nil; }
    if (sSpotlightTerminateObserver) { [wnc removeObserver:sSpotlightTerminateObserver]; sSpotlightTerminateObserver = nil; }
    if (sSpotlightHideObserver) { [wnc removeObserver:sSpotlightHideObserver]; sSpotlightHideObserver = nil; }
    DetachSpotlightObserver();
}

static void EventTapInvalidatedCallback(CFMachPortRef port, void* info) {
    (void)info;
    _externalInvalidationCount++;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_eventTap != port) return;
        [NevikeyCore stop];
        [NevikeyCore start];
        [NevikeyCore resetTyping];
    });
}

static BOOL AttachEventTapMachPort(CFMachPortRef tap) {
    if (!tap) return NO;
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    if (!src) return NO;
    _eventTap = (CFMachPortRef)CFRetain(tap);
    _runLoopSource = src;
    CFMachPortSetInvalidationCallBack(_eventTap, EventTapInvalidatedCallback);
    CFRunLoopAddSource(CFRunLoopGetMain(), _runLoopSource, kCFRunLoopCommonModes);
    return YES;
}

static void EnsureStateLoaded(void) {
    if (_stateLoaded) return;
    _stateLoaded = YES;
    NevikeyAppContext::QueryFrontMostApp();
    VKLoadSettings(true);
    pData = (vKeyHookState*)vKeyInit();
    VKLoadSmartSwitchKeyFromDefaults();
    if (vUseSmartSwitchKey && !NevikeyAppContext::CurrentState().excluded) {
        ApplySmartSwitch();
    }
}

static void InitCore(void) {
    BOOL alreadyLoaded = _stateLoaded;
    EnsureStateLoaded();
    if (alreadyLoaded) {
        RefreshInputSourceState(false);
    }
    if (!myEventSource) {
        myEventSource = CGEventSourceCreate(kCGEventSourceStatePrivate);
    }
    _lastObservedSecureInput = IsSecureEventInputEnabled() != 0;
    EnsureCoreObservers();
}

static void CheckSecureInputTransition(void) {
    bool sec = IsSecureEventInputEnabled() != 0;
    if (sec != _lastObservedSecureInput) {
        _lastObservedSecureInput = sec;
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:NevikeySecureInputDidChangeNotification object:nil];
        });
    }
}

static void ScheduleFocusAXRefreshIfNeeded(void) {
    bool allReleased = !(_flag & MODIFIER_FLAGS);
    if (_spotlightFocused.load() || (allReleased && _focusShortcutModUsed)) {
        RefreshFocusAccessibilityStateDelayed(50);
    }
    if (allReleased) _focusShortcutModUsed = false;
}

static CGEventRef EventCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void* refcon) {
    (void)refcon;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        [NevikeyCore reenableEventTap];
        return event;
    }
    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == NEVIKEY_EVENT_TAG) {
        return event;
    }
    if (type == kCGEventScrollWheel) {
        if (CGEventGetIntegerValueField(event, kCGScrollWheelEventMomentumPhase) == 0 &&
            (_lastFlag != 0 || (CGEventGetFlags(event) & MODIFIER_FLAGS))) {
            _lastFlag = 0;
            _modifierChordUsed = true;
        }
        return event;
    }
    _proxy = proxy;

    bool isMouseDown = (type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown || type == kCGEventOtherMouseDown);
    _flag = CGEventGetFlags(event);
    _keycode = (type == kCGEventKeyDown) ? (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) : (CGKeyCode)0xFFFF;
    if (type == kCGEventKeyDown) {
        RecordPhysicalKeyDown(_keycode);
    }
    if (_flag & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl)) {
        _focusShortcutModUsed = true;
    }
    if (isMouseDown || type == kCGEventFlagsChanged || _lastObservedSecureInput) {
        CheckSecureInputTransition();
    }

    if (_recordingHotkey.load()) {
        _lastFlag = 0;
        _modifierChordUsed = (_flag & MODIFIER_FLAGS) != 0;
        return event;
    }

    bool targetingSelf = [NSApp isActive] ||
                         (type == kCGEventKeyDown && (pid_t)CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID) == getpid());
    if ((NevikeyAppContext::CurrentState().excluded && !targetingSelf && !_spotlightFocused.load()) ||
        (vOtherLanguage && _otherInputLanguage)) {
        _lastFlag = 0;
        _modifierChordUsed = (_flag & MODIFIER_FLAGS) != 0;
        return event;
    }

    if (type == kCGEventKeyDown && vPerformLayoutCompat) {
        _keycode = NevikeyLayoutCompat::FastConvertEventToKeyboardLayoutCompatKeyCode(event, _keycode);
    }

    // Switch language shortcut
    if (type == kCGEventKeyDown) {
        if (GET_SWITCH_KEY(vSwitchKeyStatus) == 0xFE || GET_SWITCH_KEY(vSwitchKeyStatus) != _keycode) {
            _lastFlag = 0;
            if (_flag & MODIFIER_FLAGS) _modifierChordUsed = true;
        } else if (CheckHotKey(vSwitchKeyStatus, _flag, true)) {
            if (CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat)) return NULL;
            SwitchLanguage();
            _lastFlag = 0;
            return NULL;
        }
    } else if (isMouseDown) {
        _lastFlag = 0;
        if (_flag & MODIFIER_FLAGS) _modifierChordUsed = true;
    } else if (type == kCGEventFlagsChanged && _modifierChordUsed) {
        _lastFlag = 0;
        if (!(_flag & MODIFIER_FLAGS)) _modifierChordUsed = false;
        ScheduleFocusAXRefreshIfNeeded();
        return event;
    } else if (type == kCGEventFlagsChanged) {
        CGEventFlags mods = _flag & MODIFIER_FLAGS;
        CGEventFlags targetMods = 0;
        if (HAS_CONTROL(vSwitchKeyStatus)) targetMods |= kCGEventFlagMaskControl;
        if (HAS_OPTION(vSwitchKeyStatus)) targetMods |= kCGEventFlagMaskAlternate;
        if (HAS_COMMAND(vSwitchKeyStatus)) targetMods |= kCGEventFlagMaskCommand;
        if (HAS_SHIFT(vSwitchKeyStatus)) targetMods |= kCGEventFlagMaskShift;

        if (mods & ~targetMods) {
            _modifierChordUsed = true;
            _lastFlag = 0;
        }
        if (mods == 0) {
            if (_modifierChordUsed) {
                _modifierChordUsed = false;
            } else if (_lastFlag != 0 && GET_SWITCH_KEY(vSwitchKeyStatus) == 0xFE && CheckHotKey(vSwitchKeyStatus, _lastFlag, false)) {
                SwitchLanguage();
            }
            _lastFlag = 0;
        } else {
            CGEventFlags added = mods & ~_lastFlag;
            CGEventFlags removed = _lastFlag & ~mods;
            if (added != 0 && removed == 0) {
                _lastFlag = mods;
            } else if (removed != 0) {
                if (!_modifierChordUsed && GET_SWITCH_KEY(vSwitchKeyStatus) == 0xFE && CheckHotKey(vSwitchKeyStatus, _lastFlag, false)) {
                    SwitchLanguage();
                }
                _lastFlag = 0;
                _modifierChordUsed = true;
            }
        }
        ScheduleFocusAXRefreshIfNeeded();
        return event;
    }

    if (type != kCGEventKeyDown && !isMouseDown) {
        return event;
    }

    if (type == kCGEventKeyDown) {
        int64_t rawTargetPid = CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID);
        if (rawTargetPid > 0) {
            pid_t targetPid = (pid_t)rawTargetPid;
            if (ResolveTargetPidIsSpotlight(targetPid)) {
                _activeSpotlightPid.store(targetPid);
                if (!_spotlightFocused.load()) {
                    ++_axGen;
                    SetSpotlightFocused(true, true);
                }
            } else if (_spotlightFocused.load() && !IsAnySpotlightPanelOnScreen(nullptr)) {
                ++_axGen;
                SetSpotlightFocused(false, false);
            }
        }
    }

    bool isNavKey = !isMouseDown && (_keycode == KEY_TAB || _keycode == KEY_RETURN || _keycode == KEY_ENTER ||
                     _keycode == KEY_ESC || _keycode == KEY_UP || _keycode == KEY_DOWN ||
                     _keycode == KEY_LEFT || _keycode == KEY_RIGHT);
    bool isShortcut = !isMouseDown && (_flag & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl)) != 0;
    bool refreshFocusDelayed = isMouseDown || isShortcut ||
                               _keycode == KEY_ESC || _keycode == KEY_RETURN || _keycode == KEY_ENTER || _keycode == KEY_TAB;

    // Strict E mode: never auto-switch E -> V, never transform keys (zero latency pass-through).
    if (vLanguage == 0) {
        _spotlightNeedsPostDeleteSync = false;
        if (isMouseDown || (type == kCGEventKeyDown && _keycode != KEY_DELETE)) {
            _autoFixUndo.active = false;
        }
        ResetDoubleWord();
        if (refreshFocusDelayed) {
            _focusMayHaveChanged = true;
            RefreshFocusAccessibilityStateDelayed(50);
            if (_spotlightFocused.load()) ScheduleSpotlightDismissRecheck();
        } else if (type == kCGEventKeyDown && _focusMayHaveChanged) {
            RefreshFocusAccessibilityState();
            _focusMayHaveChanged = false;
        }
        return event;
    }

    if (isMouseDown || isNavKey || isShortcut) {
        _focusMayHaveChanged = true;
        if (refreshFocusDelayed) {
            RefreshFocusAccessibilityStateDelayed(50);
            if (_spotlightFocused.load()) ScheduleSpotlightDismissRecheck();
        }
    } else if (type == kCGEventKeyDown && _focusMayHaveChanged) {
        RefreshFocusAccessibilityState();
        _focusMayHaveChanged = false;
    }

    bool isRepeat = !isMouseDown && (CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0);

    // Backspace immediately after automatic English restore puts original word back (staying in V mode).
    if (type == kCGEventKeyDown && !isRepeat && _keycode == KEY_DELETE && _autoFixUndo.active && !(OTHER_CONTROL_KEY)) {
        if (UndoAutoFixWithBackspace()) return NULL;
    }
    if (type == kCGEventKeyDown || isMouseDown) {
        _autoFixUndo.active = false;
    }

    if (isMouseDown) {
        _spotlightNeedsPostDeleteSync = false;
        ResetDoubleWord();
        RequestNewSession();
        return event;
    }

    // Held-key autorepeat fix: non-Delete repeats reset typing session and pass through untouched;
    // held Backspace deletes character-by-character through the engine to stay in sync.
    if (isRepeat && _keycode != KEY_DELETE) {
        ResetEngineSession();
        return event;
    }

    if (_spotlightFocused.load() && _keycode == KEY_DELETE && !(OTHER_CONTROL_KEY)) {
        _spotlightNeedsPostDeleteSync = true;
    } else if (_spotlightNeedsPostDeleteSync && _keycode != KEY_DELETE) {
        _spotlightNeedsPostDeleteSync = false;
        if (!isShortcut && _keycode != KEY_ESC && _keycode != KEY_RETURN && _keycode != KEY_ENTER &&
            _keycode != KEY_TAB && _keycode != KEY_UP && _keycode != KEY_DOWN) {
            ResetDoubleWord();
            SyncSpotlightWordFromAX();
        }
    }

    if (_enAfterDouble) {
        if (HandleDoubleMarkWordContinuation()) {
            _spotlightNeedsPostDeleteSync = false;
            return NULL;
        }
        return event;
    }

    // Normal Vietnamese Telex + bilingual English auto-restore in V mode
    vAutoSwitchRequest = -1;
    vKeyHandleEvent(vKeyEvent::Keyboard,
                    vKeyEventState::KeyDown,
                    _keycode,
                    (_flag & kCGEventFlagMaskShift) ? 1 : ((_flag & kCGEventFlagMaskAlphaShift) ? 2 : 0),
                    (OTHER_CONTROL_KEY) && !PLAIN_ARROW && !PLAIN_NUMPAD_ENTER);

    if (pData->code == vDoNothing) {
        return event;
    }
    if (pData->code == vWillProcess || pData->code == vRestore || pData->code == vRestoreAndStartNewSession) {
        bool autoSwitchAtBreak = (vAutoSwitchRequest == 0) && !IsLetterKey(_keycode);
        int correctedCount = pData->newCharCount;
        SendEngineOutput();
        if (vAutoSwitchRequest == 0) {
            ApplyAutoSwitchToEnglish(correctedCount, autoSwitchAtBreak);
        }
    }
    return NULL;
}

static void HandleFrontmostAppChangedForApp(NSRunningApplication* front) {
    if (NevikeyAppContext::IsIgnoredFrontApp(front)) {
        if (front && front.processIdentifier == getpid()) {
            SetSpotlightFocused(false, false);
        }
        if (NevikeyAppContext::ClearFrontAppIfDead()) {
            _isFrontAppBrowser.store(false);
            _cachedIsAddressBar.store(false);
            RequestNewSession();
        }
        _focusMayHaveChanged = true;
        return;
    }
    SetSpotlightFocused(false, false);

    NevikeyAppContext::QueryFrontMostApp();
    NevikeyAppContext::UpdateFrontExcluded();
    bool isBrowser = NevikeyAppContext::CurrentState().isBrowser;
    _isFrontAppBrowser.store(isBrowser);
    if (!isBrowser) _cachedIsAddressBar.store(false);

    OnFocusChanged();
    RequestNewSession();
    RefreshInputSourceState(true);
    if (_eventTap && !CGEventTapIsEnabled(_eventTap)) {
        [NevikeyCore reenableEventTap];
    }
    if (vUseSmartSwitchKey && !NevikeyAppContext::CurrentState().excluded) {
        ApplySmartSwitch();
    }
}

} // namespace

@implementation NevikeyCore

+ (BOOL)isAccessibilityTrusted {
    return AXIsProcessTrusted();
}

+ (void)requestAccessibility {
    NSDictionary* options = @{(__bridge NSString*)kAXTrustedCheckOptionPrompt: @YES};
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}

+ (BOOL)start {
    if (_eventTap) return YES;
    if (!_inited) { InitCore(); _inited = YES; }
    RefreshInputSourceState(false);
    EnsureCoreObservers();
    CGEventMask mask = (1 << kCGEventKeyDown) | (1 << kCGEventFlagsChanged) | (1 << kCGEventScrollWheel) |
                       (1 << kCGEventLeftMouseDown) | (1 << kCGEventRightMouseDown) | (1 << kCGEventOtherMouseDown);
    CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, EventCallback, NULL);
    if (!tap) return NO;
    if (!AttachEventTapMachPort(tap)) {
        CFMachPortSetInvalidationCallBack(tap, NULL);
        CFMachPortInvalidate(tap);
        CFRelease(tap);
        return NO;
    }
    CFRelease(tap);
    CGEventTapEnable(_eventTap, true);
    VKPostRunningDidChange();
    return YES;
}

+ (void)stop {
    BOOL wasRunning = (_eventTap != NULL);
    RemoveCoreObservers();
    ++_axGen;
    if (_runLoopSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), _runLoopSource, kCFRunLoopCommonModes);
        CFRelease(_runLoopSource);
        _runLoopSource = NULL;
    }
    if (_eventTap) {
        CFMachPortSetInvalidationCallBack(_eventTap, NULL);
        CGEventTapEnable(_eventTap, false);
        CFMachPortInvalidate(_eventTap);
        CFRelease(_eventTap);
        _eventTap = NULL;
    }
    _proxy = NULL;
    ResetEngineSession();
    ResetRecentPhysicalKeys();
    _cachedIsAddressBar.store(false);
    _focusMayHaveChanged = true;
    _lastFlag = 0;
    _modifierChordUsed = false;
    _focusShortcutModUsed = false;
    if (wasRunning) {
        VKPostRunningDidChange();
    }
}

+ (BOOL)isRunning {
    return _eventTap != NULL && CGEventTapIsEnabled(_eventTap);
}

+ (void)reenableEventTap {
    if (!_eventTap) return;
    if (!AXIsProcessTrusted()) {
        [self stop];
        return;
    }
    BOOL wasDisabled = !CGEventTapIsEnabled(_eventTap);
    CGEventTapEnable(_eventTap, true);
    [self resetTyping];
    if (!CGEventTapIsEnabled(_eventTap)) {
        [self stop];
        return;
    }
    if (wasDisabled) {
        VKPostRunningDidChange();
    }
}

+ (int)language {
    EnsureStateLoaded();
    return vLanguage;
}

+ (void)setLanguageByUser:(int)language {
    EnsureStateLoaded();
    if (vOtherLanguage && _otherInputLanguage) return;
    if (vLanguage == language) return;
    vLanguage = language ? 1 : 0;
    ResetDoubleWord();
    _autoFixUndo.active = false;
    VKLanguageChanged(_spotlightFocused.load() ? NO : YES);
    vAutoSwitchForget();
    startNewSession();
}

+ (void)reloadSettings {
    BOOL wasLoaded = _stateLoaded;
    EnsureStateLoaded();
    if (wasLoaded) {
        VKLoadSettings(false);
        if (!_smartSwitchModified && !_smartSwitchLoadedNonEmpty &&
            [[NSUserDefaults standardUserDefaults] dataForKey:@"smartSwitchKey"].length > 2) {
            VKLoadSmartSwitchKeyFromDefaults();
        }
    }
    VKLanguageChanged(NO);
}

+ (void)frontmostAppChanged {
    EnsureStateLoaded();
    HandleFrontmostAppChangedForApp([[NSWorkspace sharedWorkspace] frontmostApplication]);
}

+ (void)applicationDidTerminate:(nullable NSRunningApplication *)app {
    EnsureStateLoaded();
    if (app != nil) {
        pid_t termPid = app.processIdentifier;
        if (termPid > 0 && termPid == _lastKnownNonSpotlightTargetPid) {
            _lastKnownNonSpotlightTargetPid = 0;
        }
        pid_t trackedFrontPid = NevikeyAppContext::CurrentState().pid;
        if (trackedFrontPid > 0 && termPid != trackedFrontPid) {
            return;
        }
    }
    HandleFrontmostAppChangedForApp([[NSWorkspace sharedWorkspace] frontmostApplication]);
}

+ (void)activeSpaceChanged {
    EnsureStateLoaded();
    _focusMayHaveChanged = true;
    [self resetTyping];
    RequestNewSession();
    if (_spotlightFocused.load()) {
        RefreshFocusAccessibilityState();
    }
}

+ (BOOL)frontAppIsExcluded {
    EnsureStateLoaded();
    return NevikeyAppContext::CurrentState().excluded ? YES : NO;
}

+ (BOOL)isOtherInputLanguage {
    EnsureStateLoaded();
    return (vOtherLanguage && _otherInputLanguage) ? YES : NO;
}

+ (NSString *)frontAppName {
    EnsureStateLoaded();
    return NevikeyAppContext::FrontAppDisplayName();
}

+ (NSString *)frontAppIdentifier {
    EnsureStateLoaded();
    return NevikeyAppContext::CurrentState().bundleId ?: @"UnknownApp";
}

+ (BOOL)frontAppMatchesIdentifier:(NSString *)identifier {
    EnsureStateLoaded();
    return NevikeyAppContext::FrontAppMatchesIdentifier(identifier) ? YES : NO;
}

+ (nullable NSString *)extractWineExeFromProcArgsBuffer:(const void *)bytes length:(size_t)size {
    return NevikeyAppContext::ExtractWineExeFromProcArgsBuffer(bytes, size);
}

+ (nullable NSDictionary<NSString *, NSString *> *)resolveRunningApp:(NSRunningApplication *)app {
    return NevikeyAppContext::ResolveRunningApp(app);
}

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)runningWineApps {
    return NevikeyAppContext::RunningWineApps();
}

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)runningRawExecutableApps {
    return NevikeyAppContext::RunningRawExecutableApps();
}

+ (nullable NSString *)resolveMacPathForWineExe:(NSString *)wineExe {
    return NevikeyAppContext::ResolveMacPathFromWineExe(wineExe, nil, nil, nil);
}

+ (nullable NSString *)resolveHostBundleIdentifierForPath:(NSString *)path
                                            resolvedPath:(NSString *_Nullable *_Nullable)outHostPath {
    NSString *bid = nil;
    NSString *host = NevikeyAppContext::ResolveHostAppBundlePath(path, &bid);
    if (outHostPath) *outHostPath = host;
    return bid;
}

+ (nullable NSString *)steamGameNameForPath:(NSString *)path {
    return NevikeyAppContext::SteamGameNameForPath(path);
}

+ (nullable NSImage *)iconForExecutablePath:(nullable NSString *)exePath
                                hostAppPath:(nullable NSString *)hostAppPath {
    return NevikeyAppContext::IconForExecutablePath(exePath, hostAppPath);
}

+ (NSString *)canonicalPathForPath:(nullable NSString *)path {
    return NevikeyAppContext::CanonicalPath(path);
}

+ (void)clearAppCaches {
    NevikeyAppContext::ClearAppCaches();
}

+ (int)hotkeyKeyCodeForEvent:(NSEvent *)event {
    EnsureStateLoaded();
    int code = event.keyCode;
    if (vPerformLayoutCompat) {
        bool hasNonShiftMods = (event.modifierFlags & (NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagCommand)) != 0;
        if (hasNonShiftMods) {
            code = NevikeyLayoutCompat::LayoutCompatUnshiftedKeyCode((CGKeyCode)code);
        } else {
            code = NevikeyLayoutCompat::ConvertKeyStringToKeyCode(event.charactersIgnoringModifiers, (CGKeyCode)code);
        }
    }
    return code;
}

+ (void)setRecordingHotkey:(BOOL)recording {
    bool on = recording ? true : false;
    _recordingHotkey.store(on);
    _lastFlag = 0;
    _modifierChordUsed = false;
}

+ (void)resetTyping {
    EnsureStateLoaded();
    ResetEngineSession();
}

+ (void)handleInputSourceNotification:(NSNotification *)note {
    (void)note;
    if ([NSThread isMainThread]) {
        RefreshInputSourceState(true);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            RefreshInputSourceState(true);
        });
    }
}

@end

#if defined(DEBUG) || defined(TESTING)
#import "NevikeyCoreTestable.h"

extern "C" {
    int VKTest_GetLanguage(void) { return vLanguage; }
    void VKTest_SetLanguage(int lang) { vLanguage = lang; }
    int VKTest_GetAutoSwitchRequest(void) { return vAutoSwitchRequest; }
    void VKTest_SetAutoSwitchRequest(int req) { vAutoSwitchRequest = req; }
    void VKTest_ApplyAutoSwitchToEnglish(int correctedCount, bool atWordBreak) {
        ApplyAutoSwitchToEnglish(correctedCount, atWordBreak);
    }
    void VKTest_ApplySmartSwitch(void) { ApplySmartSwitch(); }
    void VKTest_SetSwitchKeyStatus(int status) { vSwitchKeyStatus = status; }
    int VKTest_GetSwitchKeyStatus(void) { return vSwitchKeyStatus; }
    bool VKTest_GetEnAfterDouble(void) { return _enAfterDouble; }

    int64_t VKTest_GetNevikeyEventTag(void) { return GetNevikeyEventTag(); }
    bool VKTest_GetFocusMayHaveChanged(void) { return _focusMayHaveChanged; }
    void VKTest_SetFocusMayHaveChanged(bool changed) { _focusMayHaveChanged = changed; }
    void VKTest_OnFocusChanged(void) { OnFocusChanged(); }
    void VKTest_FrontmostAppChangedForApp(NSRunningApplication* app) {
        EnsureStateLoaded();
        HandleFrontmostAppChangedForApp(app);
    }
    void VKTest_SetAutoFixUndoActive(bool active, int removeCount, NSString* text, int language) {
        _autoFixUndo.active = active;
        _autoFixUndo.removeCount = removeCount;
        _autoFixUndo.language = language;
        if (text.length > 0) {
            NSUInteger n = MIN(text.length, (NSUInteger)MAX_BUFF);
            [text getCharacters:_autoFixUndo.text range:NSMakeRange(0, n)];
            _autoFixUndo.textCount = (int)n;
        } else {
            _autoFixUndo.textCount = 0;
        }
    }
    bool VKTest_IsAutoFixUndoActive(void) { return _autoFixUndo.active; }
    CGEventRef VKTest_InvokeEventCallback(CGEventType type, CGEventRef event) {
        if (!_inited) { InitCore(); _inited = YES; }
        return EventCallback(NULL, type, event, NULL);
    }
    int VKTest_ComputeBackspaceCount(bool addressBar, int extCode, int rawBackspaceCount, bool* outEmitEmpty) {
        return ComputeBackspaceCountForOutput(addressBar, extCode, rawBackspaceCount, outEmitEmpty);
    }

    bool VKTest_WineMatchesExcludedPaths(pid_t pid, NSString* cwd, NSSet<NSString*>* excludedPaths) {
        return NevikeyAppContext::WineMatchesExcludedPaths(pid, cwd, excludedPaths);
    }
    bool VKTest_FrontAppMatchesExcludedWithCwd(NSString* appId, NSString* displayName, NSString* path, NSString* wineExe, bool isWine, pid_t pid, NSString* cwd, NSSet<NSString*>* excludedSet) {
        auto& st = NevikeyAppContext::CurrentState();
        auto saved = st;
        st.bundleId = appId;
        st.displayName = displayName;
        st.path = path;
        st.wineExe = wineExe;
        st.isWine = isWine;
        st.pid = pid;

        NSSet<NSString*>* expanded = NevikeyAppContext::ExpandExcludedPathsFromSet(excludedSet);
        bool matched = NevikeyAppContext::FrontAppMatchesExcluded(excludedSet, expanded, cwd);

        st = saved;
        return matched;
    }
    bool VKTest_FrontAppMatchesExcludedForState(NSString* appId, NSString* displayName, NSString* path, NSString* wineExe, bool isWine, pid_t pid, NSSet<NSString*>* excludedSet) {
        return VKTest_FrontAppMatchesExcludedWithCwd(appId, displayName, path, wineExe, isWine, pid, nil, excludedSet);
    }
    NSString* VKTest_GetProcessCWD(pid_t pid) { return NevikeyAppContext::GetProcessCWD(pid); }

    bool VKTest_IsBrowserAddressBar(void) { return IsBrowserAddressBar(); }
    bool VKTest_IsBrowserAddressBarRole(CFStringRef role, bool inWebContent) {
        return IsBrowserAddressBarRole(role, inWebContent);
    }
    bool VKTest_IsAXWebContentElement(AXUIElementRef element) {
        return IsAXWebContentElement(element);
    }
    bool VKTest_IsWebContentFromAncestorRoles(NSArray<NSString*>* ancestorRoles, bool hasStartTextMarker) {
        return IsWebContentFromAncestorRoles(ancestorRoles, hasStartTextMarker);
    }
    void VKTest_SetFrontAppBrowser(bool isBrowser) {
        _isFrontAppBrowser.store(isBrowser);
        if (!isBrowser) _cachedIsAddressBar.store(false);
    }
    void VKTest_SetCachedAddressBar(bool isAddressBar) { _cachedIsAddressBar.store(isAddressBar); }
    void VKTest_RefreshFocusAccessibilityState(void) { RefreshFocusAccessibilityState(); }
    dispatch_queue_t VKTest_AXFocusQueue(void) { return AXFocusQueue(); }

    void VKTest_SetSpotlightMode(int mode) {
        vSpotlightMode = (mode >= 0 && mode <= 2) ? mode : 0;
    }
    int VKTest_GetSpotlightMode(void) { return vSpotlightMode; }
    void VKTest_SetSystemLanguageOverride(int langOverride) {
        _testSystemLanguageOverride = (langOverride == 0 || langOverride == 1) ? langOverride : -1;
    }
    int VKTest_GetSystemPreferredSpotlightLanguage(void) { return SystemPreferredSpotlightLanguage(); }
    void VKTest_SetSpotlightFocused(bool focused, bool isTextField) {
        SetSpotlightFocused(focused, isTextField);
    }
    bool VKTest_IsSpotlightFocused(void) { return _spotlightFocused.load(); }
    bool VKTest_ShouldUseSpotlightCompletionDelete(void) { return ShouldUseSpotlightCompletionDelete(); }
    int VKTest_CurrentDeleteStrategy(void) { return (int)CurrentDeleteStrategy(); }
    bool VKTest_ShouldUseAutocompleteWorkaround(void) { return ShouldUseAutocompleteWorkaround(); }
    bool VKTest_IsSpotlightBundleID(NSString* bundleId) { return IsSpotlightBundleID(bundleId); }

    bool VKTest_HandleHotkeyFlagsChanged(CGEventFlags flags) {
        if (!_inited) { InitCore(); _inited = YES; }
        int initialLanguage = vLanguage;
        CGEventRef ev = CGEventCreate(NULL);
        if (ev) {
            CGEventSetType(ev, kCGEventFlagsChanged);
            CGEventSetFlags(ev, flags);
            EventCallback(NULL, kCGEventFlagsChanged, ev, NULL);
            CFRelease(ev);
        }
        return vLanguage != initialLanguage;
    }
    bool VKTest_IsOtherInputLanguage(NSString* sourceID, NSString* sourceType, NSArray<NSString*>* languages) {
        return NevikeyLayoutCompat::IsOtherInputLanguage((__bridge CFStringRef)sourceID, (__bridge CFStringRef)sourceType, (__bridge CFArrayRef)languages);
    }
    void VKTest_SetOtherInputLanguage(bool other) {
        if (!_inited) { InitCore(); _inited = YES; }
        _otherInputLanguage = other;
    }
    bool VKTest_GetOtherInputLanguage(void) {
        return _otherInputLanguage;
    }
    int ConvertKeyStringToKeyCode(NSString* keyString, CGKeyCode fallback) {
        return NevikeyLayoutCompat::ConvertKeyStringToKeyCode(keyString, fallback);
    }
    CGKeyCode FastConvertEventToKeyboardLayoutCompatKeyCode(CGEventRef keyEvent, CGKeyCode fallback) {
        return NevikeyLayoutCompat::FastConvertEventToKeyboardLayoutCompatKeyCode(keyEvent, fallback);
    }
    CGKeyCode VKTest_MapUnshiftedKeyFromLayout(CFDataRef layoutData, CGKeyCode fallback) {
        if (!layoutData) return fallback;
        const UCKeyboardLayout* keyboardLayout = (const UCKeyboardLayout*)CFDataGetBytePtr(layoutData);
        return NevikeyLayoutCompat::MapUnshiftedKeyFromLayout(keyboardLayout, fallback);
    }
    void VKTest_SetPerformLayoutCompat(int enabled) { vPerformLayoutCompat = enabled; }
    int VKTest_GetPerformLayoutCompat(void) { return vPerformLayoutCompat; }

    void VKTest_AttachEventTapPort(CFMachPortRef port) {
        [NevikeyCore stop];
        AttachEventTapMachPort(port);
    }
    bool VKTest_HasActiveEventTapPort(void) { return _eventTap != NULL; }
    int VKTest_GetExternalInvalidationCount(void) { return _externalInvalidationCount; }
    uint64_t VKTest_GetAXGeneration(void) { return _axGen.load(); }
    void VKTest_SetSpotlightPID(pid_t pid) {
        if (pid <= 0) {
            for (int s = 0; s < kSpotlightSlotCount; s++) {
                _spotlightSlots[s].pid.store(0);
            }
            _activeSpotlightPid.store(0);
        } else {
            _spotlightSlots[kSpotlightSlotCampo].pid.store(pid);
            _spotlightSlots[kSpotlightSlotClassic].pid.store(0);
            _activeSpotlightPid.store(pid);
        }
        _lastKnownNonSpotlightTargetPid = 0;
    }
    void VKTest_SetSpotlightSlotPID(int slot, pid_t pid) {
        if (slot < 0 || slot >= kSpotlightSlotCount) return;
        _spotlightSlots[slot].pid.store(pid > 0 ? pid : 0);
        if (pid <= 0 && _activeSpotlightPid.load() != 0 && !IsTrackedSpotlightPid(_activeSpotlightPid.load())) {
            _activeSpotlightPid.store(0);
        }
        _lastKnownNonSpotlightTargetPid = 0;
    }
    void VKTest_SetSpotlightTextBeforeCaretOverride(NSString* text) {
        if (text == nil) {
            _hasTestSpotlightTextBeforeCaretOverride = false;
            _testSpotlightTextBeforeCaretOverride = nil;
        } else {
            _hasTestSpotlightTextBeforeCaretOverride = true;
            _testSpotlightTextBeforeCaretOverride = [text copy];
        }
    }
    void VKTest_SetSpotlightOnScreenOverride(int overrideVal) {
        _testSpotlightOnScreenOverride = (overrideVal == 0 || overrideVal == 1) ? overrideVal : -1;
    }
    bool VKTest_InspectFocusedIsSpotlight(void) {
        return InspectFocusedAccessibilityContext().isSpotlight;
    }
    id VKTest_GetInputSourceChangeObserver(void) { return sInputSourceChangeObserver; }
    id VKTest_GetWakeObserver(void) { return sWakeObserver; }
    void VKTest_SetCaptureSyntheticEvents(bool enabled) {
        _captureSyntheticEvents = enabled;
        if (!enabled) {
            [_capturedSyntheticEvents removeAllObjects];
        } else if (!_capturedSyntheticEvents) {
            _capturedSyntheticEvents = [[NSMutableArray alloc] init];
        }
    }
    NSArray<NSString*>* VKTest_CopyCapturedSyntheticEvents(void) {
        NSArray<NSString*>* copy = _capturedSyntheticEvents ? [_capturedSyntheticEvents copy] : @[];
        [_capturedSyntheticEvents removeAllObjects];
        return copy;
    }
    CGKeyCode VKTest_GetLastPostTextKeyCode(void) { return _lastPostTextKeyCode; }
    CGEventFlags VKTest_GetLastPostTextDownFlags(void) { return _lastPostTextDownFlags; }
    CGEventFlags VKTest_GetLastPostTextUpFlags(void) { return _lastPostTextUpFlags; }
    CGKeyCode VKTest_GetLastSendKeyCode(void) { return _lastSendKeyCode; }
    CGEventFlags VKTest_GetLastSendKeyDownFlags(void) { return _lastSendKeyDownFlags; }
    CGEventFlags VKTest_GetLastSendKeyUpFlags(void) { return _lastSendKeyUpFlags; }
    CGKeyCode VKTest_GetPrevSendNavKeyCode(void) { return _prevSendNavKeyCode; }
    CGEventFlags VKTest_GetPrevSendNavDownFlags(void) { return _prevSendNavDownFlags; }
    CGEventFlags VKTest_GetPrevSendNavUpFlags(void) { return _prevSendNavUpFlags; }
    CGKeyCode VKTest_GetLastSendNavKeyCode(void) { return _lastSendNavKeyCode; }
    CGEventFlags VKTest_GetLastSendNavDownFlags(void) { return _lastSendNavDownFlags; }
    CGEventFlags VKTest_GetLastSendNavUpFlags(void) { return _lastSendNavUpFlags; }
    CGEventFlags VKTest_ComputeSanitizedSyntheticFlags(CGEventRef ev, CGKeyCode key, CGEventFlags callerFlags) {
        return SanitizedSyntheticFlags(ev, key, ExtractWantedUserModifiers(callerFlags));
    }
    void VKTest_ResetRecentPhysicalKeys(void) {
        ResetRecentPhysicalKeys();
        _lastPostTextKeyCode = 0xFFFF;
        _lastPostTextDownFlags = 0;
        _lastPostTextUpFlags = 0;
        _lastSendKeyCode = 0xFFFF;
        _lastSendKeyDownFlags = 0;
        _lastSendKeyUpFlags = 0;
        _prevSendNavKeyCode = 0xFFFF;
        _prevSendNavDownFlags = 0;
        _prevSendNavUpFlags = 0;
        _lastSendNavKeyCode = 0xFFFF;
        _lastSendNavDownFlags = 0;
        _lastSendNavUpFlags = 0;
    }
    void VKTest_SetHeldKeyMaskOverride(bool active, uint64_t mask) {
        _testHeldKeyOverrideActive = active;
        _testHeldKeyMask = mask;
    }
    void VKTest_SetDirtySyntheticFlagsOverride(CGEventFlags dirtyFlags) {
        _testDirtyEventFlags = dirtyFlags;
    }
}
#endif
