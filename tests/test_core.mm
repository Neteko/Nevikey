#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <IOKit/hidsystem/IOLLEvent.h>
#import <cassert>
#import <cstdlib>
#import <cstring>
#import <iostream>
#import <utility>
#import <vector>
#import <unistd.h>
#import "NevikeyCore.h"
#import "NevikeyCoreTestable.h"
#import "AppContext.h"
#import "SmartSwitchKey.h"
#import "mac.h"

static CGEventRef makeKeyDown(CGKeyCode keyCode, CGEventFlags flags = 0, int64_t autorepeat = 0) {
    CGEventRef ev = CGEventCreateKeyboardEvent(NULL, keyCode, true);
    assert(ev != NULL);
    CGEventSetFlags(ev, flags);
    CGEventSetIntegerValueField(ev, kCGKeyboardEventAutorepeat, autorepeat);
    return ev;
}

static void testAutorepeatHoldInVMode() {
    VKTest_SetOtherInputLanguage(false);
    VKTest_SetLanguage(1);
    VKTest_SetSwitchKeyStatus(0x7A000206); // Option+Z
    [NevikeyCore resetTyping];

    // Initial key press (d, non-repeat)
    CGEventRef ev1 = makeKeyDown(KEY_D, 0, 0);
    CGEventRef r1 = VKTest_InvokeEventCallback(kCGEventKeyDown, ev1);
    assert(r1 == ev1); // pass initial 'd'
    CFRelease(ev1);

    // Held repeat of 'd': MUST pass through untouched and NOT produce đ or swallow repeat
    for (int i = 0; i < 4; i++) {
        CGEventRef rep = makeKeyDown(KEY_D, 0, 1);
        CGEventRef rr = VKTest_InvokeEventCallback(kCGEventKeyDown, rep);
        assert(rr == rep);
        CFRelease(rep);
    }

    // Fresh non-repeat 'd' after holding 'd' MUST NOT turn into 'đ' because repeat reset the session
    CGEventRef after = makeKeyDown(KEY_D, 0, 0);
    CGEventRef ra = VKTest_InvokeEventCallback(kCGEventKeyDown, after);
    assert(ra == after);
    CFRelease(after);

    // Same repeat pass-through check for 'w' and 'a'
    CGEventRef w0 = makeKeyDown(KEY_W, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, w0) == w0);
    CFRelease(w0);
    CGEventRef wRep = makeKeyDown(KEY_W, 0, 1);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, wRep) == wRep);
    CFRelease(wRep);

    NSLog(@"  [PASS] Autorepeat hold resets session and passes key repeats untouched in V mode");
}

static void testStrictEnglishModeNeverAutoSwitches() {
    VKTest_SetLanguage(0);
    VKTest_SetAutoSwitchRequest(-1);
    [NevikeyCore resetTyping];

    // Simulate WASD + Space game inputs and Vietnamese-looking sequence ("dda tieesng ")
    CGKeyCode seq[] = { KEY_D, KEY_D, KEY_A, KEY_SPACE, KEY_T, KEY_I, KEY_E, KEY_E, KEY_S, KEY_N, KEY_G, KEY_SPACE };
    for (CGKeyCode kc : seq) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        CGEventRef res = VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        assert(res == ev);
        assert(VKTest_GetLanguage() == 0);
        CFRelease(ev);
    }
    NSLog(@"  [PASS] Strict E mode passes all keys through untouched and never switches E -> V");
}

static void testVModeNeverAutoSwitchesToE() {
    VKTest_SetLanguage(1);
    VKTest_SetAutoFixUndoActive(false, 0, @"", 1);

    VKTest_ApplyAutoSwitchToEnglish(4, true);
    assert(VKTest_GetLanguage() == 1);
    assert(VKTest_IsAutoFixUndoActive() == false); // no vAutoSwitchUndoCount set -> undo stays inactive until RememberAutoFix has data

    VKTest_ApplyAutoSwitchToEnglish(3, false);
    assert(VKTest_GetLanguage() == 1);
    assert(VKTest_GetEnAfterDouble() == true);

    [NevikeyCore resetTyping];
    assert(VKTest_GetEnAfterDouble() == false);
    NSLog(@"  [PASS] ApplyAutoSwitchToEnglish always stays in V mode");
}

static void testHotkeysAndRepeatSuppression() {
    VKTest_SetLanguage(1);
    VKTest_SetSwitchKeyStatus(0x7A000206); // Option + Z
    [NevikeyCore resetTyping];

    // First Option+Z switches V(1) -> E(0) and swallows event
    CGEventRef hk1 = makeKeyDown(KEY_Z, kCGEventFlagMaskAlternate, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, hk1) == NULL);
    assert(VKTest_GetLanguage() == 0);
    CFRelease(hk1);

    // Repeating Option+Z must be swallowed and NOT bounce back to V(1)
    CGEventRef hkRep = makeKeyDown(KEY_Z, kCGEventFlagMaskAlternate, 1);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, hkRep) == NULL);
    assert(VKTest_GetLanguage() == 0);
    CFRelease(hkRep);

    // Release modifiers, then test modifier-only hotkey Ctrl+Shift (key = 0xFE)
    assert(!VKTest_HandleHotkeyFlagsChanged(0));
    VKTest_SetSwitchKeyStatus(0x000009FE); // Ctrl(0x100) + Shift(0x800) + noKey(0xFE)
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskControl | kCGEventFlagMaskShift);
    bool toggled = VKTest_HandleHotkeyFlagsChanged(0);
    assert(toggled);
    assert(VKTest_GetLanguage() == 1);

    VKTest_SetSwitchKeyStatus(0x7A000206);
    NSLog(@"  [PASS] Switch hotkey toggles cleanly and ignores held hotkey autorepeat");
}

static void testExcludedAppsAndWineMatching() {
    NSSet<NSString*>* excluded = [NSSet setWithObjects:@"com.apple.ScreenSharing", @"MyGame.exe", @"/Applications/Remote.app", nil];

    assert(VKTest_FrontAppMatchesExcludedForState(@"com.apple.ScreenSharing", @"Screen Sharing", @"/System/Library/CoreServices/Applications/Screen Sharing.app", nil, false, 999, excluded));
    assert(VKTest_FrontAppMatchesExcludedForState(@"com.example.remote", @"Remote", @"/Applications/Remote.app/Contents/MacOS/Remote", nil, false, 999, excluded));
    assert(VKTest_FrontAppMatchesExcludedWithCwd(@"wine:c:/games/mygame.exe", @"MyGame", @"/opt/wine/bin/wine64", @"C:\\Games\\MyGame.exe", true, 999, @"/Users/test/Bottle", excluded));
    assert(!VKTest_FrontAppMatchesExcludedForState(@"com.apple.TextEdit", @"TextEdit", @"/System/Applications/TextEdit.app", nil, false, 999, excluded));

    // Verify procargs2 buffer parsing skips wine helper exes and extracts main .exe
    std::vector<char> buf;
    int argc = 4;
    buf.insert(buf.end(), reinterpret_cast<const char*>(&argc), reinterpret_cast<const char*>(&argc) + sizeof(argc));
    const char* parts[] = { "/usr/local/bin/wine64", "\0", "wine64.exe", "-silent", "C:\\Games\\EldenRing\\eldenring.exe" };
    buf.insert(buf.end(), parts[0], parts[0] + std::strlen(parts[0]) + 1);
    buf.push_back('\0');
    buf.insert(buf.end(), parts[2], parts[2] + std::strlen(parts[2]) + 1);
    buf.insert(buf.end(), parts[3], parts[3] + std::strlen(parts[3]) + 1);
    buf.insert(buf.end(), parts[4], parts[4] + std::strlen(parts[4]) + 1);

    NSString* exe = [NevikeyCore extractWineExeFromProcArgsBuffer:buf.data() length:buf.size()];
    assert([exe isEqualToString:@"C:\\Games\\EldenRing\\eldenring.exe"]);

    NSLog(@"  [PASS] Excluded apps and Wine .exe matching");
}

static void testAXAddressBarAndLayoutCompat() {
    VKTest_SetFrontAppBrowser(true);
    VKTest_SetCachedAddressBar(true);
    assert(VKTest_IsBrowserAddressBar() == true);

    bool emitEmpty = false;
    int cnt1 = VKTest_ComputeBackspaceCount(true, 1, 2, &emitEmpty);
    assert(emitEmpty == true && cnt1 == 3);
    int cnt2 = VKTest_ComputeBackspaceCount(true, 4, 2, &emitEmpty);
    assert(emitEmpty == false && cnt2 == 2);

    VKTest_SetFrontAppBrowser(false);
    assert(VKTest_IsBrowserAddressBar() == false);

    assert(VKTest_IsBrowserAddressBarRole(kAXTextFieldRole, false) == true);
    assert(VKTest_IsBrowserAddressBarRole(kAXTextFieldRole, true) == false);

    __block BOOL queueRan = NO;
    dispatch_sync(VKTest_AXFocusQueue(), ^{ queueRan = YES; });
    assert(queueRan == YES);

    assert(ConvertKeyStringToKeyCode(@"z", 0) == KEY_Z);
    assert(ConvertKeyStringToKeyCode(@"[", 0) == KEY_LEFT_BRACKET);
    assert(ConvertKeyStringToKeyCode(@"]", 0) == KEY_RIGHT_BRACKET);
    assert(ConvertKeyStringToKeyCode(@"w", 0) == KEY_W);

    assert(VKTest_IsOtherInputLanguage(@"com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", (__bridge NSString*)kTISTypeKeyboardInputMode, @[@"ja"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.US", (__bridge NSString*)kTISTypeKeyboardLayout, @[@"en"]) == false);

    assert(VKTest_GetNevikeyEventTag() != 0);
    NSLog(@"  [PASS] Async AX address bar, Backspace count, LayoutCompat, EventTag");
}

static void testSpotlightModesAndOverrides() {
    VKTest_SetFrontAppBrowser(false);
    VKTest_SetCachedAddressBar(false);
    VKTest_SetSpotlightFocused(false, false);

    // 1) Always E mode (1): start in V(1) -> enter Spotlight -> E(0), keys pass raw -> exit Spotlight -> V(1)
    VKTest_SetSpotlightMode(1);
    VKTest_SetLanguage(1);
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 0);
    assert(VKTest_ShouldUseSpotlightCompletionDelete() == true);
    assert(VKTest_ShouldUseAutocompleteWorkaround() == false);
    assert(VKTest_CurrentDeleteStrategy() == 2);
    CGEventRef dKey = makeKeyDown(KEY_D, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, dKey) == dKey);
    CFRelease(dKey);

    // Manual hotkey toggle inside Spotlight must NOT corrupt restored underlying language on exit
    CGEventRef hk = makeKeyDown(KEY_Z, kCGEventFlagMaskAlternate, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, hk) == NULL);
    assert(VKTest_GetLanguage() == 1);
    CFRelease(hk);
    VKTest_SetSpotlightFocused(false, false);
    assert(VKTest_IsSpotlightFocused() == false);
    assert(VKTest_GetLanguage() == 1);
    assert(VKTest_ShouldUseSpotlightCompletionDelete() == false);
    assert(VKTest_ShouldUseAutocompleteWorkaround() == false);

    // 2) Always V mode (2): start in E(0) -> enter Spotlight -> V(1) + Spotlight completion-safe delete (2) -> exit -> E(0)
    VKTest_SetSpotlightMode(2);
    VKTest_SetLanguage(0);
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_GetLanguage() == 1);
    assert(VKTest_ShouldUseSpotlightCompletionDelete() == true);
    assert(VKTest_ShouldUseAutocompleteWorkaround() == false);
    assert(VKTest_CurrentDeleteStrategy() == 2);
    VKTest_SetSpotlightFocused(false, false);
    assert(VKTest_GetLanguage() == 0);
    assert(VKTest_ShouldUseSpotlightCompletionDelete() == false);

    // 3) Follow macOS system language mode (0): switches to E when macOS is English, V when macOS is Vietnamese
    VKTest_SetSpotlightMode(0);
    VKTest_SetSystemLanguageOverride(0);
    VKTest_SetLanguage(1);
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_GetLanguage() == 0);
    assert(VKTest_ShouldUseSpotlightCompletionDelete() == true);
    assert(VKTest_ShouldUseAutocompleteWorkaround() == false);
    assert(VKTest_CurrentDeleteStrategy() == 2);
    VKTest_SetSpotlightFocused(false, false);
    assert(VKTest_GetLanguage() == 1);

    VKTest_SetSystemLanguageOverride(1);
    VKTest_SetLanguage(0);
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_GetLanguage() == 1);
    assert(VKTest_ShouldUseSpotlightCompletionDelete() == true);
    assert(VKTest_CurrentDeleteStrategy() == 2);
    VKTest_SetSpotlightFocused(false, false);
    assert(VKTest_GetLanguage() == 0);

    id rawPrefLangs = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("AppleLanguages"), kCFPreferencesAnyApplication));
    NSArray* prefLangs = [rawPrefLangs isKindOfClass:[NSArray class]] ? (NSArray*)rawPrefLangs : [NSLocale preferredLanguages];
    NSString* firstLang = ([prefLangs.firstObject isKindOfClass:[NSString class]]) ? ((NSString*)prefLangs.firstObject).lowercaseString : @"";
    int expectedSysLang = ([firstLang isEqualToString:@"vi"] || [firstLang hasPrefix:@"vi-"] || [firstLang hasPrefix:@"vi_"]) ? 1 : 0;
    VKTest_SetSystemLanguageOverride(-1);
    assert(VKTest_GetSystemPreferredSpotlightLanguage() == expectedSysLang);

    // 4) Both macOS 26/27 Spotlight bundles (com.apple.campo & com.apple.Spotlight)
    assert(VKTest_IsSpotlightBundleID(@"com.apple.campo") == true);
    assert(VKTest_IsSpotlightBundleID(@"com.apple.Spotlight") == true);
    assert(VKTest_IsSpotlightBundleID(@"com.apple.Safari") == false);

    // 5) Deletion strategy dispatch on macOS 26+: Spotlight (even in Apps Browsing initial role) -> Left+FwdDel (2),
    // Browser address bar -> U+202F (1), normal app -> Direct (0)
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_ShouldUseSpotlightCompletionDelete() == true);
    assert(VKTest_ShouldUseAutocompleteWorkaround() == false);
    assert(VKTest_CurrentDeleteStrategy() == 2);

    VKTest_SetSpotlightFocused(true, false);
    assert(VKTest_ShouldUseSpotlightCompletionDelete() == true);
    assert(VKTest_CurrentDeleteStrategy() == 2);

    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetFrontAppBrowser(true);
    VKTest_SetCachedAddressBar(true);
    assert(VKTest_ShouldUseAutocompleteWorkaround() == true);
    assert(VKTest_CurrentDeleteStrategy() == 1);
    VKTest_SetFrontAppBrowser(false);
    VKTest_SetCachedAddressBar(false);
    assert(VKTest_CurrentDeleteStrategy() == 0);

    // 6) Exiting Spotlight via app activation (e.g., pressing Enter on a Spotlight result) must restore saved language
    NSRunningApplication* targetApp = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.finder"].firstObject
                                   ?: [NSWorkspace sharedWorkspace].frontmostApplication;
    if (targetApp) {
        clearAllSmartSwitchKeys();
        VKTest_SetSpotlightMode(1);
        VKTest_SetLanguage(1);
        VKTest_SetSpotlightFocused(true, true);
        assert(VKTest_IsSpotlightFocused() == true);
        assert(VKTest_GetLanguage() == 0);
        VKTest_FrontmostAppChangedForApp(targetApp);
        assert(VKTest_IsSpotlightFocused() == false);
        assert(VKTest_GetLanguage() == 1);
    }

    NSLog(@"  [PASS] Spotlight modes (Follow / Always E / Always V), exit restore, bundle IDs, and macOS 26+ deletion strategies");
}

static void testMemoryAndNullGuards() {
    NSSet<NSString*>* excluded = [NSSet setWithObject:@"com.apple.Safari"];
    assert(VKTest_FrontAppMatchesExcludedForState(nil, nil, nil, nil, false, 0, excluded) == false);

    auto& st = NevikeyAppContext::CurrentState();
    auto saved = st;

    st.bundleId = nil;
    assert(NevikeyAppContext::HasSmartSwitchContext() == false);
    VKTest_ApplySmartSwitch();

    st.bundleId = @"UnknownApp";
    assert(NevikeyAppContext::HasSmartSwitchContext() == false);
    VKTest_ApplySmartSwitch();

    st.bundleId = @"";
    assert(NevikeyAppContext::HasSmartSwitchContext() == false);
    VKTest_ApplySmartSwitch();

    st = saved;

    VKTest_SetLanguage(0);
    [NevikeyCore reloadSettings];
    assert(VKTest_GetLanguage() == 0);
    VKTest_SetLanguage(1);
    [NevikeyCore reloadSettings];
    assert(VKTest_GetLanguage() == 1);

    NSLog(@"  [PASS] Null/empty bundleId SmartSwitch & exclusion guards + reloadSettings preserves language");
}

static void testOtherInputLanguageStrictBlocking() {
    NSString* layoutType = (__bridge NSString*)kTISTypeKeyboardLayout;
    NSString* modeType = (__bridge NSString*)kTISTypeKeyboardInputMode;
    NSString* paletteType = (__bridge NSString*)kTISTypeCharacterPalette;

    // Allowed: ABC, US, and primary English ("en", "en-*", "en_*") keyboard layouts
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.ABC", layoutType, @[@"en"]) == false);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.ABC", layoutType, nil) == false);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.US", layoutType, @[@"en", @"fr", @"de"]) == false);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.US", layoutType, @[]) == false);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.British", layoutType, @[@"en-GB", @"en"]) == false);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.Australian", layoutType, @[@"en_AU"]) == false);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.Dvorak", layoutType, @[@"en"]) == false);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.Colemak", layoutType, @[@"en"]) == false);

    // Blocked: non-English layouts that also list "en" as a secondary language
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.French", layoutType, @[@"fr", @"en"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.German", layoutType, @[@"de", @"en"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.ABC-AZERTY", layoutType, @[@"fr", @"en"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.Vietnamese", layoutType, @[@"vi", @"en"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.Czech", layoutType, @[@"cs", @"en"]) == true);

    // Blocked: non-Latin layouts, missing metadata, and all Input Modes / Palettes
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.Russian", layoutType, @[@"ru"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"org.custom.keylayout.Unknown", layoutType, @[]) == true);
    assert(VKTest_IsOtherInputLanguage(nil, layoutType, nil) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.keylayout.US", nil, @[@"en"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", modeType, @[@"ja"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.inputmethod.Kotoeri.RomajiTyping.Roman", modeType, @[@"en"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.inputmethod.SCIM.ITABC", modeType, @[@"zh-Hans"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.inputmethod.Korean.2SetKorean", modeType, @[@"ko"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.inputmethod.VietnameseIM.VietnameseTelex", modeType, @[@"vi"]) == true);
    assert(VKTest_IsOtherInputLanguage(@"com.apple.CharacterPaletteIM", paletteType, @[@"en"]) == true);

    // Blocked EventCallback & public API behavior in V mode when _otherInputLanguage == true
    VKTest_SetLanguage(1);
    VKTest_SetSwitchKeyStatus(0x7A000206); // Option + Z
    [NevikeyCore resetTyping];
    VKTest_SetOtherInputLanguage(true);
    assert([NevikeyCore isOtherInputLanguage] == YES);

    CGEventRef d1 = makeKeyDown(KEY_D, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, d1) == d1);
    CFRelease(d1);
    CGEventRef d2 = makeKeyDown(KEY_D, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, d2) == d2);
    CFRelease(d2);

    // Hotkeys (key+modifier and modifier-only) must pass through and not toggle V/E
    CGEventRef hk = makeKeyDown(KEY_Z, kCGEventFlagMaskAlternate, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, hk) == hk);
    assert(VKTest_GetLanguage() == 1);
    CFRelease(hk);

    VKTest_SetSwitchKeyStatus(0x000009FE); // Ctrl + Shift
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskControl | kCGEventFlagMaskShift);
    assert(VKTest_HandleHotkeyFlagsChanged(0) == false);
    assert(VKTest_GetLanguage() == 1);
    VKTest_SetSwitchKeyStatus(0x7A000206);

    // Pending AutoFix Backspace undo must NOT fire while blocked
    VKTest_SetAutoFixUndoActive(true, 4, @"test", 1);
    CGEventRef del = makeKeyDown(KEY_DELETE, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, del) == del);
    CFRelease(del);

    // Manual setLanguageByUser is ignored while blocked
    [NevikeyCore setLanguageByUser:0];
    assert(VKTest_GetLanguage() == 1);

    VKTest_SetAutoFixUndoActive(false, 0, @"", 1);
    VKTest_SetOtherInputLanguage(false);
    assert([NevikeyCore isOtherInputLanguage] == NO);

    // Event-driven notifications refresh input source state immediately without background polling
    [NevikeyCore reloadSettings];
    bool liveOther = VKTest_GetOtherInputLanguage();
    assert(VKTest_GetInputSourceChangeObserver() != nil);

    VKTest_SetOtherInputLanguage(!liveOther);
    [[NSNotificationCenter defaultCenter] postNotificationName:NSTextInputContextKeyboardSelectionDidChangeNotification object:nil];
    assert(VKTest_GetOtherInputLanguage() == liveOther);

    VKTest_SetOtherInputLanguage(!liveOther);
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:(__bridge NSString*)kTISNotifyEnabledKeyboardInputSourcesChanged
                      object:nil
                    userInfo:nil
          deliverImmediately:YES];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    assert(VKTest_GetOtherInputLanguage() == liveOther);

    VKTest_SetOtherInputLanguage(false);
    NSLog(@"  [PASS] Strict ABC/US/en allowlist blocks non-English layouts, IMEs, hotkeys, and undo");
}

static void DummyMachPortCallback(CFMachPortRef port, void* msg, CFIndex size, void* info) {
    (void)port; (void)msg; (void)size; (void)info;
}

static void testEventDrivenTapRecoveryWithoutWatchdog() {
    int baseInvalidations = VKTest_GetExternalInvalidationCount();

    CFMachPortRef p1 = CFMachPortCreate(kCFAllocatorDefault, DummyMachPortCallback, NULL, NULL);
    assert(p1 != NULL);
    VKTest_AttachEventTapPort(p1);
    assert(VKTest_HasActiveEventTapPort() == true);

    // External Mach port invalidation must trigger callback on run loop without any timer
    CFMachPortInvalidate(p1);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    assert(VKTest_GetExternalInvalidationCount() == baseInvalidations + 1);
    CFRelease(p1);

    // Intentional [NevikeyCore stop] must clear invalidation callback first and NOT fire recovery
    CFMachPortRef p2 = CFMachPortCreate(kCFAllocatorDefault, DummyMachPortCallback, NULL, NULL);
    assert(p2 != NULL);
    VKTest_AttachEventTapPort(p2);
    assert(VKTest_HasActiveEventTapPort() == true);
    [NevikeyCore stop];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    assert(VKTest_HasActiveEventTapPort() == false);
    assert(VKTest_GetExternalInvalidationCount() == baseInvalidations + 1);
    CFRelease(p2);

    // Out-of-band CGEventTapDisabledByTimeout / UserInput pass through cleanly
    CGEventRef dummy = makeKeyDown(KEY_A, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventTapDisabledByTimeout, dummy) == dummy);
    assert(VKTest_InvokeEventCallback(kCGEventTapDisabledByUserInput, dummy) == dummy);
    CFRelease(dummy);

    NSLog(@"  [PASS] Event-driven CFMachPort invalidation recovery & clean stop without watchdog timer");
}

static void testZeroPollingFocusAndSpotlightGuards() {
    VKTest_SetOtherInputLanguage(false);
    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetSpotlightPID(0);

    // Item 5: Plain Shift typing must NOT schedule 50ms AX refresh; Command chord release MUST.
    VKTest_SetFocusMayHaveChanged(false);
    uint64_t gen0 = VKTest_GetAXGeneration();
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskShift);
    CGEventRef shiftN = makeKeyDown(KEY_N, kCGEventFlagMaskShift, 0);
    VKTest_InvokeEventCallback(kCGEventKeyDown, shiftN);
    CFRelease(shiftN);
    VKTest_HandleHotkeyFlagsChanged(0);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
    assert(VKTest_GetAXGeneration() == gen0);

    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskCommand);
    CGEventRef cmdL = makeKeyDown(KEY_L, kCGEventFlagMaskCommand, 0);
    VKTest_InvokeEventCallback(kCGEventKeyDown, cmdL);
    CFRelease(cmdL);
    VKTest_HandleHotkeyFlagsChanged(0);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
    assert(VKTest_GetAXGeneration() > gen0);

    // Item 2: Spotlight onscreen panel resilience during transient AX miss, and clean synchronous exit when panel disappears
    VKTest_SetSpotlightMode(1);
    VKTest_SetLanguage(1);
    VKTest_SetSpotlightPID(7777);
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_GetLanguage() == 0);

    // While Spotlight's panel is onscreen, transient AX failure on knownSpotlightPid and mismatched targetPid keep Spotlight E mode active
    VKTest_SetSpotlightOnScreenOverride(1);
    assert(VKTest_InspectFocusedIsSpotlight() == true);

    CGEventRef toSpot = makeKeyDown(KEY_D, 0, 0);
    CGEventSetIntegerValueField(toSpot, kCGEventTargetUnixProcessID, 7777);
    VKTest_InvokeEventCallback(kCGEventKeyDown, toSpot);
    CFRelease(toSpot);
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 0);

    CGEventRef toOtherOnscreen = makeKeyDown(KEY_D, 0, 0);
    CGEventSetIntegerValueField(toOtherOnscreen, kCGEventTargetUnixProcessID, 8888);
    VKTest_InvokeEventCallback(kCGEventKeyDown, toOtherOnscreen);
    CFRelease(toOtherOnscreen);
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 0);

    // Once Spotlight's panel is offscreen, AX miss and mismatched targetPid exit Spotlight cleanly and restore saved language
    VKTest_SetSpotlightOnScreenOverride(0);
    assert(VKTest_InspectFocusedIsSpotlight() == false);

    CGEventRef toOther = makeKeyDown(KEY_D, 0, 0);
    CGEventSetIntegerValueField(toOther, kCGEventTargetUnixProcessID, 8888);
    VKTest_InvokeEventCallback(kCGEventKeyDown, toOther);
    CFRelease(toOther);
    assert(VKTest_IsSpotlightFocused() == false);
    assert(VKTest_GetLanguage() == 1);
    VKTest_SetSpotlightOnScreenOverride(-1);
    VKTest_SetSpotlightPID(0);

    // Item 1: NevikeySecureInputDidChangeNotification on flags transition when Secure Input changes
    __block int secNotifs = 0;
    id obs = [[NSNotificationCenter defaultCenter]
        addObserverForName:NevikeySecureInputDidChangeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification* n) {
                    (void)n;
                    secNotifs++;
                }];
    OSStatus err = EnableSecureEventInput();
    bool secEnabled = (IsSecureEventInputEnabled() != 0);
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskCommand);
    VKTest_HandleHotkeyFlagsChanged(0);
    if (err == noErr) DisableSecureEventInput();
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskCommand);
    VKTest_HandleHotkeyFlagsChanged(0);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    [[NSNotificationCenter defaultCenter] removeObserver:obs];
    if (secEnabled) {
        assert(secNotifs >= 1);
    }

    NSLog(@"  [PASS] Zero-polling Shift AX guard, synchronous Spotlight target-PID exit, and Secure Input transition notify");
}

static void testAuditBugFixes() {
    VKTest_SetOtherInputLanguage(false);
    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetSpotlightPID(0);

    // 1) Finding 1: Recording hotkey lets current switch shortcut & modifier-only chord pass without toggling
    VKTest_SetLanguage(1);
    VKTest_SetSwitchKeyStatus(0x7A000206); // Option + Z
    [NevikeyCore resetTyping];
    [NevikeyCore setRecordingHotkey:YES];
    CGEventRef recHk = makeKeyDown(KEY_Z, kCGEventFlagMaskAlternate, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, recHk) == recHk);
    assert(VKTest_GetLanguage() == 1);
    CFRelease(recHk);

    VKTest_SetSwitchKeyStatus(0x000009FE); // Ctrl + Shift
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskControl | kCGEventFlagMaskShift);
    assert(VKTest_HandleHotkeyFlagsChanged(0) == false);
    assert(VKTest_GetLanguage() == 1);
    [NevikeyCore setRecordingHotkey:NO];
    VKTest_SetSwitchKeyStatus(0x7A000206);

    CGEventRef liveHk = makeKeyDown(KEY_Z, kCGEventFlagMaskAlternate, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, liveHk) == NULL);
    assert(VKTest_GetLanguage() == 0);
    CFRelease(liveHk);

    // 2) Finding 2: Excluded background app must NOT disable Nevikey's own window (PracticeStep), and clears Spotlight
    auto& st = NevikeyAppContext::CurrentState();
    auto savedState = st;
    st.excluded = true;
    VKTest_SetLanguage(1);
    [NevikeyCore resetTyping];

    CGEventRef selfD1 = makeKeyDown(KEY_D, 0, 0);
    CGEventSetIntegerValueField(selfD1, kCGEventTargetUnixProcessID, getpid());
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, selfD1) == selfD1);
    CFRelease(selfD1);

    CGEventRef selfD2 = makeKeyDown(KEY_D, 0, 0);
    CGEventSetIntegerValueField(selfD2, kCGEventTargetUnixProcessID, getpid());
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, selfD2) == NULL); // Telex 'dd' -> 'đ' works inside self
    CFRelease(selfD2);

    CGEventRef extHk = makeKeyDown(KEY_Z, kCGEventFlagMaskAlternate, 0);
    CGEventSetIntegerValueField(extHk, kCGEventTargetUnixProcessID, 88888);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, extHk) == extHk); // External excluded app still blocked
    assert(VKTest_GetLanguage() == 1);
    CFRelease(extHk);
    st = savedState;

    VKTest_SetSpotlightMode(1);
    VKTest_SetLanguage(1);
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_IsSpotlightFocused() == true);
    VKTest_FrontmostAppChangedForApp([NSRunningApplication currentApplication]);
    assert(VKTest_IsSpotlightFocused() == false);

    // 3) Finding 3: Deleting "abc." (1 tap + 3 repeats) resets word-start context so "how " auto-restores
    VKTest_SetLanguage(1);
    [NevikeyCore resetTyping];
    CGKeyCode dotPrefix[] = { KEY_A, KEY_B, KEY_C, KEY_DOT };
    for (CGKeyCode kc : dotPrefix) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    CGEventRef tapDel = makeKeyDown(KEY_DELETE, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, tapDel) == tapDel);
    CFRelease(tapDel);
    for (int i = 0; i < 3; i++) {
        CGEventRef repDel = makeKeyDown(KEY_DELETE, 0, 1);
        assert(VKTest_InvokeEventCallback(kCGEventKeyDown, repDel) == repDel);
        CFRelease(repDel);
    }

    CGKeyCode howWord[] = { KEY_H, KEY_O, KEY_W };
    for (CGKeyCode kc : howWord) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    CGEventRef spAfterReset = makeKeyDown(KEY_SPACE, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, spAfterReset) == NULL);
    assert(VKTest_IsAutoFixUndoActive() == true);
    CFRelease(spAfterReset);

    // 4) Finding 6: Shift+Space after NAS, Numpad KEY_ENTER, and doubled-tone '(' and '\'' endings
    VKTest_SetLanguage(1);
    [NevikeyCore resetTyping];
    CGKeyCode nasWord[] = { KEY_N, KEY_A, KEY_S };
    for (CGKeyCode kc : nasWord) {
        CGEventRef ev = makeKeyDown(kc, kCGEventFlagMaskShift, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    CGEventRef shiftSpace = makeKeyDown(KEY_SPACE, kCGEventFlagMaskShift, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, shiftSpace) == NULL);
    assert(VKTest_IsAutoFixUndoActive() == true);
    CFRelease(shiftSpace);

    [NevikeyCore resetTyping];
    CGKeyCode how2[] = { KEY_H, KEY_O, KEY_W };
    for (CGKeyCode kc : how2) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    CGEventRef numEnter = makeKeyDown(KEY_ENTER, kCGEventFlagMaskNumericPad, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, numEnter) == NULL);
    CFRelease(numEnter);

    [NevikeyCore resetTyping];
    CGKeyCode passWord[] = { KEY_P, KEY_A, KEY_S, KEY_S };
    for (CGKeyCode kc : passWord) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    CGEventRef openParen = makeKeyDown(KEY_9, kCGEventFlagMaskShift, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, openParen) == NULL);
    assert(VKTest_IsAutoFixUndoActive() == true);
    CFRelease(openParen);

    [NevikeyCore resetTyping];
    CGKeyCode bossWord[] = { KEY_B, KEY_O, KEY_S, KEY_S };
    for (CGKeyCode kc : bossWord) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    CGEventRef quoteEnd = makeKeyDown(KEY_QUOTE, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, quoteEnd) == NULL);
    assert(VKTest_IsAutoFixUndoActive() == true);
    CFRelease(quoteEnd);

    // 5) Finding 8b: Plain kCGEventKeyDown notifies when Secure Input turns off
    __block int keySecNotifs = 0;
    id secObs = [[NSNotificationCenter defaultCenter]
        addObserverForName:NevikeySecureInputDidChangeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification* n) {
                    (void)n;
                    keySecNotifs++;
                }];
    OSStatus secErr = EnableSecureEventInput();
    bool secOn = (IsSecureEventInputEnabled() != 0);
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskCommand);
    VKTest_HandleHotkeyFlagsChanged(0);
    if (secErr == noErr) DisableSecureEventInput();
    CGEventRef plainA = makeKeyDown(KEY_A, 0, 0);
    VKTest_InvokeEventCallback(kCGEventKeyDown, plainA);
    CFRelease(plainA);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    [[NSNotificationCenter defaultCenter] removeObserver:secObs];
    if (secOn) {
        assert(keySecNotifs >= 1);
    }

    NSLog(@"  [PASS] Audit regression checks (hotkey recording, self window, repeat reset, Shift+Space/Enter/parens, keyDown secure notify)");
}

struct SpotlightDeleteHandlingSimulator {
    NSMutableString* text = [NSMutableString string];
    NSInteger cursor = 0;
    bool hasCompletionPill = false;
    bool feedTextBeforeCaretToCore = false;
    bool simulateSpotlightPills = true;

    void reset() {
        [text setString:@""];
        cursor = 0;
        hasCompletionPill = false;
    }

    static bool ShouldShowPillForQuery(NSString* q) {
        static NSSet<NSString*>* pills = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            pills = [NSSet setWithArray:@[
                @"d", @"D", @"đo", @"đô", @"đôn", @"đông", @"đônh", @"đônhf",
                @"h", @"ho", @"hô", @"hoo", @"hoom", @"hôm", @"hi", @"hin", @"hinh", @"hinhf",
                @"k", @"kh", @"kho", @"khon", @"khong"
            ]];
        });
        return [pills containsObject:q];
    }

    static NSString* RawStringForKeyCode(CGKeyCode kc, CGEventFlags flags) {
        bool upper = (flags & kCGEventFlagMaskShift) != 0;
        switch (kc) {
            case KEY_A: return upper ? @"A" : @"a";
            case KEY_B: return upper ? @"B" : @"b";
            case KEY_C: return upper ? @"C" : @"c";
            case KEY_D: return upper ? @"D" : @"d";
            case KEY_E: return upper ? @"E" : @"e";
            case KEY_F: return upper ? @"F" : @"f";
            case KEY_G: return upper ? @"G" : @"g";
            case KEY_H: return upper ? @"H" : @"h";
            case KEY_I: return upper ? @"I" : @"i";
            case KEY_J: return upper ? @"J" : @"j";
            case KEY_K: return upper ? @"K" : @"k";
            case KEY_L: return upper ? @"L" : @"l";
            case KEY_M: return upper ? @"M" : @"m";
            case KEY_N: return upper ? @"N" : @"n";
            case KEY_O: return upper ? @"O" : @"o";
            case KEY_P: return upper ? @"P" : @"p";
            case KEY_Q: return upper ? @"Q" : @"q";
            case KEY_R: return upper ? @"R" : @"r";
            case KEY_S: return upper ? @"S" : @"s";
            case KEY_T: return upper ? @"T" : @"t";
            case KEY_U: return upper ? @"U" : @"u";
            case KEY_V: return upper ? @"V" : @"v";
            case KEY_W: return upper ? @"W" : @"w";
            case KEY_X: return upper ? @"X" : @"x";
            case KEY_Y: return upper ? @"Y" : @"y";
            case KEY_Z: return upper ? @"Z" : @"z";
            case KEY_DOT: return @".";
            case KEY_SPACE: return @" ";
            default: return @"?";
        }
    }

    void applyEventStream(NSArray<NSString*>* events) {
        const CGEventFlags kModMask = kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand | kCGEventFlagMaskShift;
        for (NSString* ev in events) {
            if ([ev hasPrefix:@"LEFT:"]) {
                unsigned long long flags = strtoull([ev substringFromIndex:5].UTF8String, NULL, 10);
                assert((flags & kModMask) == 0);
                // DeleteHandlingTextView.moveLeft: synchronously clears completion and moves caret left
                hasCompletionPill = false;
                if (cursor > 0) cursor--;
            } else if ([ev hasPrefix:@"FWDDEL:"]) {
                unsigned long long flags = strtoull([ev substringFromIndex:7].UTF8String, NULL, 10);
                assert((flags & kModMask) == 0);
                // DeleteHandlingTextView delete handler swallows first delete* only when completion != nil
                if (hasCompletionPill) {
                    hasCompletionPill = false;
                    continue;
                }
                if (cursor < (NSInteger)text.length) {
                    [text deleteCharactersInRange:NSMakeRange((NSUInteger)cursor, 1)];
                }
            } else if ([ev isEqualToString:@"BS"]) {
                if (hasCompletionPill) {
                    hasCompletionPill = false;
                    continue;
                }
                if (cursor > 0) {
                    [text deleteCharactersInRange:NSMakeRange((NSUInteger)(cursor - 1), 1)];
                    cursor--;
                }
            } else if ([ev hasPrefix:@"TEXT:"]) {
                NSString* s = [ev substringFromIndex:5];
                [text insertString:s atIndex:(NSUInteger)cursor];
                cursor += (NSInteger)s.length;
                if (![s isEqualToString:@"\u202F"]) {
                    hasCompletionPill = simulateSpotlightPills && ShouldShowPillForQuery(text);
                }
            }
        }
    }

    bool stepEvent(CGKeyCode kc, CGEventFlags fl = 0, int64_t rep = 0, pid_t targetPid = 0) {
        bool emittedText = false;
        if (feedTextBeforeCaretToCore) {
            VKTest_SetSpotlightTextBeforeCaretOverride([text substringToIndex:(NSUInteger)cursor]);
        }
        CGEventRef ev = makeKeyDown(kc, fl, rep);
        if (targetPid > 0) {
            CGEventSetIntegerValueField(ev, kCGEventTargetUnixProcessID, targetPid);
        }
        CGEventRef ret = VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        if (ret == ev) {
            if (kc == KEY_DELETE) {
                if (hasCompletionPill) {
                    hasCompletionPill = false;
                } else if (cursor > 0) {
                    [text deleteCharactersInRange:NSMakeRange((NSUInteger)(cursor - 1), 1)];
                    cursor--;
                }
            } else {
                NSString* raw = RawStringForKeyCode(kc, fl);
                [text insertString:raw atIndex:(NSUInteger)cursor];
                cursor += (NSInteger)raw.length;
                hasCompletionPill = simulateSpotlightPills && ShouldShowPillForQuery(text);
            }
        } else {
            NSArray<NSString*>* emitted = VKTest_CopyCapturedSyntheticEvents();
            for (NSString* entry in emitted) {
                if ([entry hasPrefix:@"TEXT:"]) {
                    emittedText = true;
                    break;
                }
            }
            applyEventStream(emitted);
        }
        CFRelease(ev);
        return emittedText;
    }

    NSString* typeKeys(const std::vector<std::pair<CGKeyCode, CGEventFlags>>& keys, pid_t targetPid = 0) {
        std::vector<std::tuple<CGKeyCode, CGEventFlags, int64_t>> evs;
        evs.reserve(keys.size());
        for (const auto& pair : keys) evs.emplace_back(pair.first, pair.second, 0);
        return typeEvents(evs, targetPid);
    }

    NSString* typeEvents(const std::vector<std::tuple<CGKeyCode, CGEventFlags, int64_t>>& keys, pid_t targetPid = 0) {
        reset();
        [NevikeyCore resetTyping];
        (void)VKTest_CopyCapturedSyntheticEvents();
        for (const auto& item : keys) {
            stepEvent(std::get<0>(item), std::get<1>(item), std::get<2>(item), targetPid);
        }
        if (feedTextBeforeCaretToCore) {
            VKTest_SetSpotlightTextBeforeCaretOverride(nil);
        }
        return [text copy];
    }
};

static void testSpotlightVietnameseDeletionAndSyncEntry() {
    VKTest_SetOtherInputLanguage(false);
    VKTest_SetFrontAppBrowser(false);
    VKTest_SetCachedAddressBar(false);
    VKTest_SetCaptureSyntheticEvents(true);

    SpotlightDeleteHandlingSimulator sim;

    // 1) Spotlight Always V mode: test every real-world doubling scenario with completion pills active
    VKTest_SetSpotlightMode(2);
    VKTest_SetLanguage(0);
    VKTest_SetSpotlightFocused(true, false); // Even when AX initially reports non-text role (Apps Browsing mode)
    assert(VKTest_GetLanguage() == 1);
    assert(VKTest_CurrentDeleteStrategy() == 2);

    assert([sim.typeKeys({{KEY_D, 0}, {KEY_D, 0}}) isEqualToString:@"đ"]);
    assert([sim.typeKeys({{KEY_H, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_F, 0}}) isEqualToString:@"hồ"]);
    assert([sim.typeKeys({{KEY_H, 0}, {KEY_O, 0}, {KEY_W, 0}, {KEY_M, 0}}) isEqualToString:@"hơm"]);
    assert([sim.typeKeys({{KEY_K, 0}, {KEY_H, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_N, 0}, {KEY_G, 0}}) isEqualToString:@"không"]);
    assert([sim.typeKeys({{KEY_K, 0}, {KEY_H, 0}, {KEY_O, 0}, {KEY_N, 0}, {KEY_G, 0}, {KEY_S, 0}}) isEqualToString:@"khóng"]);
    assert([sim.typeKeys({{KEY_D, kCGEventFlagMaskShift}, {KEY_D, kCGEventFlagMaskShift}}) isEqualToString:@"Đ"]);

    VKTest_SetSpotlightFocused(false, false);
    assert(VKTest_GetLanguage() == 0);

    // 2) Synchronous Spotlight entry on the very first keystroke (before AXFocusQueue completes)
    VKTest_SetSpotlightPID(7777);
    VKTest_SetSpotlightMode(1); // Always E
    VKTest_SetLanguage(1);
    [NevikeyCore resetTyping];
    NSString* outE = sim.typeKeys({{KEY_H, 0}, {KEY_O, 0}, {KEY_O, 0}}, 7777);
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 0);
    assert([outE isEqualToString:@"hoo"]);

    VKTest_SetSpotlightFocused(false, false);
    assert(VKTest_GetLanguage() == 1);

    VKTest_SetSpotlightMode(2); // Always V
    VKTest_SetLanguage(0);
    [NevikeyCore resetTyping];
    NSString* outV = sim.typeKeys({{KEY_K, 0}, {KEY_H, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_N, 0}, {KEY_G, 0}}, 7777);
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 1);
    assert([outV isEqualToString:@"không"]);

    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetSpotlightPID(0);
    VKTest_SetCaptureSyntheticEvents(false);

    NSLog(@"  [PASS] Spotlight Vietnamese deletion (moveLeft + ForwardDelete + BS) prevents character doubling & sync entry works on keystroke #1");
}

static void testDualSpotlightProcessesAndBackspacePillResync() {
    VKTest_SetOtherInputLanguage(false);
    VKTest_SetFrontAppBrowser(false);
    VKTest_SetCachedAddressBar(false);
    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetSpotlightPID(0);
    VKTest_SetCaptureSyntheticEvents(true);

    SpotlightDeleteHandlingSimulator sim;
    sim.feedTextBeforeCaretToCore = true;

    // 1) Simultaneous com.apple.campo (slot 0, PID 571) and com.apple.Spotlight (slot 1, PID 4123)
    VKTest_SetSpotlightSlotPID(0, 571);
    VKTest_SetSpotlightSlotPID(1, 4123);
    VKTest_SetSpotlightOnScreenOverride(0);
    VKTest_SetSpotlightMode(2); // Always V
    VKTest_SetLanguage(0);     // E outside Spotlight
    [NevikeyCore resetTyping];

    NSString* classicOut = sim.typeKeys({
        {KEY_D, 0}, {KEY_D, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_N, 0}, {KEY_G, 0}, {KEY_F, 0},
        {KEY_SPACE, 0},
        {KEY_H, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_F, 0}
    }, 4123);
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 1);
    assert([classicOut isEqualToString:@"đồng hồ"]);

    NSString* campoOut = sim.typeKeys({
        {KEY_D, 0}, {KEY_D, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_N, 0}, {KEY_G, 0}, {KEY_F, 0},
        {KEY_SPACE, 0},
        {KEY_H, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_F, 0}
    }, 571);
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 1);
    assert([campoOut isEqualToString:@"đồng hồ"]);

    // 2) Exact video regression #1: "đônhf" + 3x physical Backspace (1st swallowed by pill) + "gf" -> "đồng"
    NSString* videoReg1 = sim.typeKeys({
        {KEY_D, 0}, {KEY_D, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_N, 0}, {KEY_H, 0}, {KEY_F, 0},
        {KEY_DELETE, 0}, {KEY_DELETE, 0}, {KEY_DELETE, 0},
        {KEY_G, 0}, {KEY_F, 0}
    }, 4123);
    assert([videoReg1 isEqualToString:@"đồng"]);

    // 3) Exact video regression #2: "hoom" + 3x physical Backspace (1st swallowed by pill) + "oms" -> "hốm"
    NSString* videoReg2 = sim.typeKeys({
        {KEY_H, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_M, 0},
        {KEY_DELETE, 0}, {KEY_DELETE, 0}, {KEY_DELETE, 0},
        {KEY_O, 0}, {KEY_M, 0}, {KEY_S, 0}
    }, 4123);
    assert([videoReg2 isEqualToString:@"hốm"]);

    // Key targeted at a non-Spotlight app while panel is offscreen exits Spotlight synchronously on keystroke #1
    CGEventRef outsideEv = makeKeyDown(KEY_A, 0, 0);
    CGEventSetIntegerValueField(outsideEv, kCGEventTargetUnixProcessID, 9999);
    VKTest_InvokeEventCallback(kCGEventKeyDown, outsideEv);
    CFRelease(outsideEv);
    assert(VKTest_IsSpotlightFocused() == false);
    assert(VKTest_GetLanguage() == 0);

    // 4) Unrelated background app termination must not disturb active Spotlight session
    auto& st = NevikeyAppContext::CurrentState();
    auto savedState = st;
    st.pid = 12345;
    VKTest_SetSpotlightMode(1); // Always E
    VKTest_SetLanguage(1);
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 0);
    [NevikeyCore applicationDidTerminate:[NSRunningApplication currentApplication]];
    assert(VKTest_IsSpotlightFocused() == true);
    assert(VKTest_GetLanguage() == 0);

    VKTest_SetSpotlightFocused(false, false);
    assert(VKTest_GetLanguage() == 1);
    st = savedState;
    VKTest_SetSpotlightOnScreenOverride(-1);
    VKTest_SetSpotlightPID(0);
    VKTest_SetSpotlightTextBeforeCaretOverride(nil);
    VKTest_SetCaptureSyntheticEvents(false);

    NSLog(@"  [PASS] Dual Spotlight PIDs (campo + Spotlight), Backspace pill-swallow AX resync, and background terminate guard");
}

static void testBrowserOmniboxClassificationAndDeleteStrategy() {
    // 1) Role classification: Chromium Omnibox can expose AXTextField or AXComboBox; web fields must still be excluded
    assert(VKTest_IsBrowserAddressBarRole(kAXTextFieldRole, false) == true);
    assert(VKTest_IsBrowserAddressBarRole(kAXComboBoxRole, false) == true);
    assert(VKTest_IsBrowserAddressBarRole(kAXComboBoxRole, true) == false);
    assert(VKTest_IsBrowserAddressBarRole(kAXTextAreaRole, false) == false);

    // 2) Ancestor-walk + AXStartTextMarker web-content classifier (immune to Chromium AXDOMClassList/AXDOMIdentifier on Views)
    assert(VKTest_IsWebContentFromAncestorRoles(@[@"AXGroup", @"AXToolbar"], false) == false);
    assert(VKTest_IsWebContentFromAncestorRoles(@[@"AXGroup", @"AXGroup", @"AXWindow"], false) == false);
    assert(VKTest_IsWebContentFromAncestorRoles(@[@"AXGroup", @"AXWebArea"], true) == true);
    assert(VKTest_IsWebContentFromAncestorRoles(@[@"AXGroup", @"AXGroup", @"AXGroup", @"AXGroup", @"AXGroup", @"AXGroup", @"AXGroup", @"AXGroup", @"AXGroup", @"AXGroup"], true) == true);
    NSMutableArray<NSString*>* deepGroups = [NSMutableArray array];
    for (int i = 0; i < 64; i++) [deepGroups addObject:@"AXGroup"];
    assert(VKTest_IsWebContentFromAncestorRoles(deepGroups, false) == true);
    assert(VKTest_IsWebContentFromAncestorRoles(@[], true) == true);
    assert(VKTest_IsWebContentFromAncestorRoles(@[], false) == false);

    // 3) Browser address-bar autocomplete protection (U+202F + rawCount + 1 Backspaces) on Chromium Omnibox regressions:
    //    d[ecrypt.day/home] + d -> TEXT:\u202F, BS, BS, TEXT:đ  (not dđ)
    //    vi[key.app] + s -> TEXT:\u202F, BS, BS, TEXT:í        (not vií)
    //    viís + s -> TEXT:\u202F, BS, BS, TEXT:is                (not vvis)
    VKTest_SetSpotlightPID(0);
    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetFrontAppBrowser(true);
    VKTest_SetCachedAddressBar(true);
    VKTest_SetLanguage(1);
    assert(VKTest_IsBrowserAddressBar() == true);
    assert(VKTest_CurrentDeleteStrategy() == 1);

    VKTest_SetCaptureSyntheticEvents(true);
    auto sendRawKey = [](CGKeyCode kc) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    };

    VKTest_CopyCapturedSyntheticEvents();
    sendRawKey(KEY_D);
    assert(VKTest_CopyCapturedSyntheticEvents().count == 0);
    sendRawKey(KEY_D);
    NSArray<NSString*>* ddEvents = VKTest_CopyCapturedSyntheticEvents();
    NSArray<NSString*>* expectedDD = @[@"TEXT:\u202F", @"BS", @"BS", @"TEXT:\u0111"];
    assert([ddEvents isEqualToArray:expectedDD]);

    sendRawKey(KEY_SPACE);
    VKTest_CopyCapturedSyntheticEvents();

    sendRawKey(KEY_V);
    sendRawKey(KEY_I);
    assert(VKTest_CopyCapturedSyntheticEvents().count == 0);
    sendRawKey(KEY_S);
    NSArray<NSString*>* visEvents = VKTest_CopyCapturedSyntheticEvents();
    NSArray<NSString*>* expectedVis = @[@"TEXT:\u202F", @"BS", @"BS", @"TEXT:\u00ED"];
    assert([visEvents isEqualToArray:expectedVis]);

    sendRawKey(KEY_S);
    NSArray<NSString*>* vissEvents = VKTest_CopyCapturedSyntheticEvents();
    NSArray<NSString*>* expectedViss = @[@"TEXT:\u202F", @"BS", @"BS", @"BS", @"TEXT:vis"];
    assert([vissEvents isEqualToArray:expectedViss]);

    sendRawKey(KEY_SPACE);
    VKTest_CopyCapturedSyntheticEvents();
    VKTest_SetCaptureSyntheticEvents(false);
    VKTest_SetCachedAddressBar(false);
    VKTest_SetFrontAppBrowser(false);

    NSLog(@"  [PASS] Browser Omnibox AX classification & U+202F autocomplete deletion strategy (dd, vis, viss)");
}

static NSData* MakeSyntheticPEWithIcon(bool isPE64, uint8_t w, uint8_t h, NSData* iconPayload) {
    auto app16 = [](NSMutableData* d, uint16_t v) {
        uint8_t b[2] = { static_cast<uint8_t>(v & 0xFF), static_cast<uint8_t>((v >> 8) & 0xFF) };
        [d appendBytes:b length:2];
    };
    auto app32 = [](NSMutableData* d, uint32_t v) {
        uint8_t b[4] = {
            static_cast<uint8_t>(v & 0xFF), static_cast<uint8_t>((v >> 8) & 0xFF),
            static_cast<uint8_t>((v >> 16) & 0xFF), static_cast<uint8_t>((v >> 24) & 0xFF)
        };
        [d appendBytes:b length:4];
    };

    NSMutableData* grp = [NSMutableData data];
    uint8_t grpHdr[10] = {0,0, 1,0, 1,0, w,h,0,0};
    [grp appendBytes:grpHdr length:10];
    app16(grp, 1);
    app16(grp, 32);
    app32(grp, static_cast<uint32_t>(iconPayload.length));
    app16(grp, 1);

    NSMutableData* rsrc = [NSMutableData data];
    uint32_t rsrcRVA = 0x2000;
    auto zero12 = [rsrc]() {
        uint8_t z[12] = {0};
        [rsrc appendBytes:z length:12];
    };

    // Root dir (32B)
    zero12(); app16(rsrc, 0); app16(rsrc, 2);
    app32(rsrc, 3);  app32(rsrc, 0x80000000U | 32);
    app32(rsrc, 14); app32(rsrc, 0x80000000U | 56);
    // Lvl2 RT_ICON (24B)
    zero12(); app16(rsrc, 0); app16(rsrc, 1);
    app32(rsrc, 1);  app32(rsrc, 0x80000000U | 80);
    // Lvl2 RT_GROUP_ICON (24B)
    zero12(); app16(rsrc, 0); app16(rsrc, 1);
    app32(rsrc, 1);  app32(rsrc, 0x80000000U | 104);
    // Lvl3 RT_ICON lang (24B)
    zero12(); app16(rsrc, 0); app16(rsrc, 1);
    app32(rsrc, 1033); app32(rsrc, 128);
    // Lvl3 RT_GROUP_ICON lang (24B)
    zero12(); app16(rsrc, 0); app16(rsrc, 1);
    app32(rsrc, 1033); app32(rsrc, 144);
    // DataEntry RT_ICON (16B)
    app32(rsrc, rsrcRVA + 160); app32(rsrc, static_cast<uint32_t>(iconPayload.length));
    app32(rsrc, 0); app32(rsrc, 0);
    // DataEntry RT_GROUP_ICON (16B)
    app32(rsrc, rsrcRVA + 160 + static_cast<uint32_t>(iconPayload.length));
    app32(rsrc, static_cast<uint32_t>(grp.length));
    app32(rsrc, 0); app32(rsrc, 0);

    [rsrc appendData:iconPayload];
    [rsrc appendData:grp];

    uint16_t optSize = isPE64 ? 240 : 224;
    uint32_t rawPtr = 0x200;
    std::vector<uint8_t> pe(rawPtr, 0);
    pe[0] = 'M'; pe[1] = 'Z';
    pe[0x3C] = 0x40;
    pe[64] = 'P'; pe[65] = 'E';
    pe[70] = 1;
    pe[84] = static_cast<uint8_t>(optSize & 0xFF);
    pe[85] = static_cast<uint8_t>((optSize >> 8) & 0xFF);

    size_t opt = 88;
    uint16_t magic = isPE64 ? 0x020B : 0x010B;
    pe[opt] = static_cast<uint8_t>(magic & 0xFF);
    pe[opt + 1] = static_cast<uint8_t>((magic >> 8) & 0xFF);
    size_t numRvaOff = opt + (isPE64 ? 108 : 92);
    size_t dd2Off = opt + (isPE64 ? 128 : 112);
    pe[numRvaOff] = 16;
    uint32_t rsrcSz = static_cast<uint32_t>(rsrc.length);
    for (int i = 0; i < 4; i++) {
        pe[dd2Off + i] = static_cast<uint8_t>((rsrcRVA >> (i * 8)) & 0xFF);
        pe[dd2Off + 4 + i] = static_cast<uint8_t>((rsrcSz >> (i * 8)) & 0xFF);
    }

    size_t sec = opt + optSize;
    std::memcpy(&pe[sec], ".rsrc", 5);
    for (int i = 0; i < 4; i++) {
        pe[sec + 8 + i] = static_cast<uint8_t>((rsrcSz >> (i * 8)) & 0xFF);
        pe[sec + 12 + i] = static_cast<uint8_t>((rsrcRVA >> (i * 8)) & 0xFF);
        pe[sec + 16 + i] = static_cast<uint8_t>((rsrcSz >> (i * 8)) & 0xFF);
        pe[sec + 20 + i] = static_cast<uint8_t>((rawPtr >> (i * 8)) & 0xFF);
    }

    NSMutableData* out = [NSMutableData dataWithBytes:pe.data() length:pe.size()];
    [out appendData:rsrc];
    return out;
}

static void testSoundSourceFiveFeaturesAndPEIcons() {
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"nevikey_ss5_%@", [[NSUUID UUID] UUIDString]]];
    [fm createDirectoryAtPath:tmp withIntermediateDirectories:YES attributes:nil error:nil];

    // 1. KERN_PROCARGS2 envp (WINEPREFIX & CX_BOTTLE) + dosdevices d: symlink resolution
    auto buildProcArgs = [](NSString* execPath, NSArray<NSString*>* args, NSArray<NSString*>* envs) -> std::vector<char> {
        std::vector<char> buf;
        int argc = static_cast<int>(args.count);
        buf.insert(buf.end(), reinterpret_cast<const char*>(&argc), reinterpret_cast<const char*>(&argc) + sizeof(argc));
        const char* ep = execPath.UTF8String;
        buf.insert(buf.end(), ep, ep + std::strlen(ep) + 1);
        buf.push_back('\0');
        for (NSString* a in args) {
            const char* s = a.UTF8String;
            buf.insert(buf.end(), s, s + std::strlen(s) + 1);
        }
        for (NSString* e in envs) {
            const char* s = e.UTF8String;
            buf.insert(buf.end(), s, s + std::strlen(s) + 1);
        }
        return buf;
    };

    auto wpBuf = buildProcArgs(@"/Applications/Whisky.app/Contents/Resources/wine/bin/wine64",
                               @[@"wine64", @"\"D:\\Games\\PathOfExile.exe\""],
                               @[@"PATH=/usr/bin", @"WINEPREFIX=/Users/test/Whisky/BottleA"]);
    NSString* parsedWP = NevikeyAppContext::ExtractBottlePrefixFromProcArgsBuffer(wpBuf.data(), wpBuf.size());
    NSString* parsedExe = NevikeyAppContext::ExtractWineExeFromProcArgsBuffer(wpBuf.data(), wpBuf.size());
    assert([parsedWP isEqualToString:@"/Users/test/Whisky/BottleA"]);
    assert([parsedExe isEqualToString:@"D:\\Games\\PathOfExile.exe"]);

    auto cxBuf = buildProcArgs(@"/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wine64-preloader",
                               @[@"wine64-preloader", @"C:\\Games\\Foo.exe"],
                               @[@"CX_BOTTLE_PATH=/Users/test/CX", @"CX_BOTTLE=MyBottle"]);
    assert([NevikeyAppContext::ExtractBottlePrefixFromProcArgsBuffer(cxBuf.data(), cxBuf.size()) isEqualToString:@"/Users/test/CX/MyBottle"]);

    NSString* bottle = [tmp stringByAppendingPathComponent:@"Bottle1"];
    NSString* extDrive = [tmp stringByAppendingPathComponent:@"SSD/Games"];
    [fm createDirectoryAtPath:[bottle stringByAppendingPathComponent:@"dosdevices"] withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:extDrive withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* targetExe = [extDrive stringByAppendingPathComponent:@"PathOfExile.exe"];
    [@"stub" writeToFile:targetExe atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [fm createSymbolicLinkAtPath:[bottle stringByAppendingPathComponent:@"dosdevices/d:"]
             withDestinationPath:[tmp stringByAppendingPathComponent:@"SSD"]
                           error:nil];

    NSString* resolvedD = NevikeyAppContext::ResolveMacPathFromWineExe(@"D:\\Games\\PathOfExile.exe", bottle, @"/tmp", nil);
    assert([resolvedD isEqualToString:NevikeyAppContext::CanonicalPath(targetExe)]);

    // 2. PE32 (DIB) + PE32+ (PNG) icon extraction + malformed input guard
    NSMutableData* dib = [NSMutableData dataWithLength:40];
    uint8_t* dh = static_cast<uint8_t*>(dib.mutableBytes);
    dh[0] = 40; dh[4] = 16; dh[8] = 32; dh[12] = 1; dh[14] = 32;
    for (int i = 0; i < 16 * 16; i++) {
        uint8_t px[4] = { 255, 80, 20, 255 };
        [dib appendBytes:px length:4];
    }
    [dib appendData:[NSMutableData dataWithLength:16 * 4]];
    NSData* pe32 = MakeSyntheticPEWithIcon(false, 16, 16, dib);
    NSData* ico32 = NevikeyAppContext::ExtractICODataFromPEData(pe32);
    assert(ico32 != nil && [[NSImage alloc] initWithData:ico32].representations.count > 0);

    NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                     pixelsWide:32
                                                                     pixelsHigh:32
                                                                  bitsPerSample:8
                                                                samplesPerPixel:4
                                                                       hasAlpha:YES
                                                                       isPlanar:NO
                                                                 colorSpaceName:NSDeviceRGBColorSpace
                                                                    bytesPerRow:0
                                                                   bitsPerPixel:0];
    NSData* pngData = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSData* pe64 = MakeSyntheticPEWithIcon(true, 32, 32, pngData);
    NSString* pe64Path = [extDrive stringByAppendingPathComponent:@"Icon64.exe"];
    [pe64 writeToFile:pe64Path atomically:YES];
    NSImage* peImg64 = [NevikeyCore iconForExecutablePath:pe64Path hostAppPath:nil];
    assert(peImg64 != nil && peImg64.size.width > 0);
    assert(NevikeyAppContext::ExtractICODataFromPEData([@"MZ_BAD" dataUsingEncoding:NSUTF8StringEncoding]) == nil);

    // 3. AppBundleContainsWine (7 internal paths)
    NSString* wineBin = [tmp stringByAppendingPathComponent:@"CustomWrap.app/Contents/SharedSupport/wine/bin/wine64"];
    [fm createDirectoryAtPath:[wineBin stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    [@"#!/bin/sh\n" writeToFile:wineBin atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [fm setAttributes:@{NSFilePosixPermissions: @(0755)} ofItemAtPath:wineBin error:nil];
    assert(NevikeyAppContext::AppBundleContainsWine(wineBin) == YES);
    assert(NevikeyAppContext::AppBundleContainsWine(@"/Applications/Safari.app") == NO);

    // 4. Steam raw Mach-O game name extraction
    assert([NevikeyAppContext::SteamGameNameForPath(@"/Users/test/Library/Application Support/Steam/steamapps/common/Factorio/bin/x64/factorio") isEqualToString:@"Factorio"]);

    // 5. Outer.app/Wrapper/Inner.app + helper back-resolution + 15-char MAXCOMLEN
    NSString* iosOuter = [tmp stringByAppendingPathComponent:@"WrapperApp.app"];
    NSString* iosInner = [iosOuter stringByAppendingPathComponent:@"Wrapper/Payload.app"];
    [fm createDirectoryAtPath:iosInner withIntermediateDirectories:YES attributes:nil error:nil];
    NSData* plist = [NSPropertyListSerialization dataWithPropertyList:@{@"CFBundleIdentifier": @"com.test.ioswrap"}
                                                               format:NSPropertyListXMLFormat_v1_0
                                                              options:0
                                                                error:nil];
    [plist writeToFile:[iosInner stringByAppendingPathComponent:@"Info.plist"] atomically:YES];
    NSString* outBid = nil;
    NSString* resolvedOuter = NevikeyAppContext::ResolveHostAppBundlePath([iosInner stringByAppendingPathComponent:@"Payload"], &outBid);
    assert([resolvedOuter isEqualToString:[[NSURL fileURLWithPath:iosOuter] standardizedURL].path]);
    assert([outBid isEqualToString:@"com.test.ioswrap"]);
    assert(NevikeyAppContext::ProcessNameMatchesTruncated(@"wine64-preloade", @"wine64-preloader") == YES);

    [fm removeItemAtPath:tmp error:nil];
    NSLog(@"  [PASS] SoundSource 5 features (WINEPREFIX/CX_BOTTLE, dosdevices, PE32/PE32+ icons, Wine bundle probe, Steam, Wrapper/MAXCOMLEN)");
}

static void testAllTenAuditFixes() {
    VKTest_SetOtherInputLanguage(false);
    VKTest_SetFrontAppBrowser(false);
    VKTest_SetCachedAddressBar(false);
    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetSpotlightPID(0);
    VKTest_SetLanguage(1);
    VKTest_SetCaptureSyntheticEvents(true);

    SpotlightDeleteHandlingSimulator sim;
    sim.simulateSpotlightPills = false;

    // 1) Bug #1a: Held Backspace autorepeat mid-word preserves Vietnamese composition
    NSString* heldBsOut = sim.typeEvents({
        {KEY_T, 0, 0}, {KEY_R, 0, 0}, {KEY_U, 0, 0}, {KEY_O, 0, 0}, {KEY_W, 0, 0},
        {KEY_N, 0, 0}, {KEY_G, 0, 0}, {KEY_G, 0, 0},
        {KEY_DELETE, 0, 0}, {KEY_DELETE, 0, 1}, {KEY_DELETE, 0, 1},
        {KEY_N, 0, 0}, {KEY_G, 0, 0}, {KEY_F, 0, 0}
    });
    assert([heldBsOut isEqualToString:@"trường"]);

    // 2) Bug #2: Doubled mark key (_enAfterDouble) + Backspace restores Vietnamese composition
    NSString* doubleBs1 = sim.typeKeys({
        {KEY_T, 0}, {KEY_I, 0}, {KEY_E, 0}, {KEY_E, 0}, {KEY_S, 0}, {KEY_S, 0},
        {KEY_DELETE, 0},
        {KEY_N, 0}, {KEY_G, 0}, {KEY_S, 0}
    });
    assert(VKTest_GetEnAfterDouble() == false);
    assert([doubleBs1 isEqualToString:@"tiếng"]);

    NSString* doubleBs2 = sim.typeKeys({
        {KEY_T, 0}, {KEY_A, 0}, {KEY_S, 0}, {KEY_S, 0},
        {KEY_DELETE, 0},
        {KEY_F, 0}
    });
    assert(VKTest_GetEnAfterDouble() == false);
    assert([doubleBs2 isEqualToString:@"tà"]);

    // Review checks: vAutoSwitchUndoDoubledKeyOnBackspace returning false + continuing,
    // mid-identifier wordStartOk preserved ("foo.tass<e "), and >30 char cap reset
    NSString* doubleBsViss = sim.typeKeys({
        {KEY_V, 0}, {KEY_I, 0}, {KEY_S, 0}, {KEY_S, 0},
        {KEY_DELETE, 0}, {KEY_S, 0}
    });
    assert([doubleBsViss isEqualToString:@"ví"]);

    NSString* doubleBsMix = sim.typeKeys({
        {KEY_M, 0}, {KEY_I, 0}, {KEY_X, 0}, {KEY_X, 0},
        {KEY_DELETE, 0}, {KEY_X, 0}
    });
    assert([doubleBsMix isEqualToString:@"mĩ"]);

    NSString* doubleBsUnwind = sim.typeKeys({
        {KEY_T, 0}, {KEY_I, 0}, {KEY_E, 0}, {KEY_E, 0}, {KEY_S, 0}, {KEY_S, 0},
        {KEY_A, 0},
        {KEY_DELETE, 0}, {KEY_DELETE, 0},
        {KEY_N, 0}, {KEY_G, 0}, {KEY_S, 0}
    });
    assert([doubleBsUnwind isEqualToString:@"tiếng"]);

    NSString* doubleBsMidIdent = sim.typeKeys({
        {KEY_F, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_DOT, 0},
        {KEY_T, 0}, {KEY_A, 0}, {KEY_S, 0}, {KEY_S, 0},
        {KEY_DELETE, 0}, {KEY_E, 0}, {KEY_SPACE, 0}
    });
    assert([doubleBsMidIdent isEqualToString:@"foo.tae "]);

    // Directly prove _asWordStartOk is preserved across doubled-mark Backspace:
    // fresh word "hirr<s " -> "his ", whereas mid-identifier "foo.hirr<s " stays "foo.hí "
    NSString* doubleBsFreshWordStart = sim.typeKeys({
        {KEY_H, 0}, {KEY_I, 0}, {KEY_R, 0}, {KEY_R, 0},
        {KEY_DELETE, 0}, {KEY_S, 0}, {KEY_SPACE, 0}
    });
    assert([doubleBsFreshWordStart isEqualToString:@"his "]);

    NSString* doubleBsMidWordStart = sim.typeKeys({
        {KEY_F, 0}, {KEY_O, 0}, {KEY_O, 0}, {KEY_DOT, 0},
        {KEY_H, 0}, {KEY_I, 0}, {KEY_R, 0}, {KEY_R, 0},
        {KEY_DELETE, 0}, {KEY_S, 0}, {KEY_SPACE, 0}
    });
    assert([doubleBsMidWordStart isEqualToString:@"foo.hí "]);

    // 30-letter cap exits _enAfterDouble cleanly so Backspace doesn't rewrite earlier prefix
    std::vector<std::pair<CGKeyCode, CGEventFlags>> longDouble = {
        {KEY_T, 0}, {KEY_I, 0}, {KEY_E, 0}, {KEY_E, 0}, {KEY_S, 0}, {KEY_S, 0}
    };
    for (int i = 0; i < 31; i++) longDouble.emplace_back(KEY_A, 0);
    longDouble.emplace_back(KEY_DELETE, 0);
    NSString* longDoubleOut = sim.typeKeys(longDouble);
    assert(VKTest_GetEnAfterDouble() == false);
    assert(longDoubleOut.length == 35); // "tiees" (5) + 31 'a's - 1 BS = 35

    // 3) Bug #4: UndoAutoFixWithBackspace resyncs the restored Vietnamese word into Engine (including đ)
    NSString* undoBs1 = sim.typeKeys({
        {KEY_T, 0}, {KEY_H, 0}, {KEY_I, 0}, {KEY_S, 0}, {KEY_SPACE, 0},
        {KEY_DELETE, 0},
        {KEY_F, 0}
    });
    assert([undoBs1 isEqualToString:@"thì"]);

    NSString* undoBs2 = sim.typeKeys({
        {KEY_T, 0}, {KEY_H, 0}, {KEY_I, 0}, {KEY_S, 0}, {KEY_SPACE, 0},
        {KEY_DELETE, 0},
        {KEY_C, 0}, {KEY_H, 0}
    });
    assert([undoBs2 isEqualToString:@"thích"]);

    NSString* undoBsMixed = sim.typeKeys({
        {KEY_T, kCGEventFlagMaskShift}, {KEY_H, 0}, {KEY_I, 0}, {KEY_S, 0}, {KEY_SPACE, 0},
        {KEY_DELETE, 0},
        {KEY_F, 0}
    });
    assert([undoBsMixed isEqualToString:@"Thì"]);

    // Verify UndoAutoFixWithBackspace + đ restoration directly
    [NevikeyCore resetTyping];
    (void)VKTest_CopyCapturedSyntheticEvents();
    VKTest_SetAutoFixUndoActive(true, 4, @"đỏ", 1);
    CGEventRef undoDdDel = makeKeyDown(KEY_DELETE, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, undoDdDel) == NULL);
    CFRelease(undoDdDel);
    NSArray<NSString*>* undoDdEvents = VKTest_CopyCapturedSyntheticEvents();
    assert([undoDdEvents isEqualToArray:(@[@"BS", @"BS", @"BS", @"BS", @"TEXT:đỏ"])]);
    CGEventRef undoDdF = makeKeyDown(KEY_F, 0, 0);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, undoDdF) == NULL);
    CFRelease(undoDdF);
    NSArray<NSString*>* undoDdFEvents = VKTest_CopyCapturedSyntheticEvents();
    assert([undoDdFEvents isEqualToArray:(@[@"BS", @"TEXT:ò"])]);

    VKTest_SetCaptureSyntheticEvents(false);

    // 4) Bug #9: Modifier-only hotkey ignores active scroll wheel chord, allows momentum scroll, and clears on release in excluded/recording
    VKTest_SetLanguage(1);
    VKTest_SetSwitchKeyStatus(0x000009FE); // Ctrl + Shift
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskControl | kCGEventFlagMaskShift);
    CGEventRef scrollEv = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, 10);
    assert(scrollEv != NULL);
    CGEventSetFlags(scrollEv, kCGEventFlagMaskControl | kCGEventFlagMaskShift);
    CGEventSetIntegerValueField(scrollEv, kCGScrollWheelEventMomentumPhase, 0);
    assert(VKTest_InvokeEventCallback(kCGEventScrollWheel, scrollEv) == scrollEv);
    CFRelease(scrollEv);
    assert(VKTest_HandleHotkeyFlagsChanged(0) == false);
    assert(VKTest_GetLanguage() == 1);

    // Momentum scroll (kCGScrollWheelEventMomentumPhase != 0) must NOT cancel a fresh modifier-only hotkey tap
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskControl | kCGEventFlagMaskShift);
    CGEventRef momScroll = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, 10);
    assert(momScroll != NULL);
    CGEventSetIntegerValueField(momScroll, kCGScrollWheelEventMomentumPhase, 2);
    assert(VKTest_InvokeEventCallback(kCGEventScrollWheel, momScroll) == momScroll);
    CFRelease(momScroll);
    assert(VKTest_HandleHotkeyFlagsChanged(0) == true);
    assert(VKTest_GetLanguage() == 0);
    VKTest_SetLanguage(1);

    // Modifier held + released while excluded must NOT swallow the next modifier-only hotkey in a normal app
    auto& exclSt = NevikeyAppContext::CurrentState();
    auto savedExclSt = exclSt;
    exclSt.excluded = true;
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskControl | kCGEventFlagMaskShift);
    VKTest_HandleHotkeyFlagsChanged(0);
    exclSt = savedExclSt;
    VKTest_HandleHotkeyFlagsChanged(kCGEventFlagMaskControl | kCGEventFlagMaskShift);
    assert(VKTest_HandleHotkeyFlagsChanged(0) == true);
    assert(VKTest_GetLanguage() == 0);
    VKTest_SetLanguage(1);

    VKTest_SetSwitchKeyStatus(0x7A000206);

    // 5) Bug #10: KEY_TAB triggers delayed AX refresh & ApplySmartSwitch resets _enAfterDouble/_autoFixUndo
    [NevikeyCore resetTyping];
    uint64_t gen0 = VKTest_GetAXGeneration();
    CGEventRef tabEv = makeKeyDown(KEY_TAB, 0, 0);
    VKTest_InvokeEventCallback(kCGEventKeyDown, tabEv);
    CFRelease(tabEv);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
    assert(VKTest_GetAXGeneration() > gen0);

    auto& st = NevikeyAppContext::CurrentState();
    auto saved = st;
    st.bundleId = @"com.apple.Safari";
    setAppInputMethodStatus("com.apple.Safari", 0);
    VKTest_SetLanguage(1);
    VKTest_ApplyAutoSwitchToEnglish(3, false);
    VKTest_SetAutoFixUndoActive(true, 4, @"thí", 1);
    assert(VKTest_GetEnAfterDouble() == true);
    assert(VKTest_IsAutoFixUndoActive() == true);
    VKTest_ApplySmartSwitch();
    assert(VKTest_GetLanguage() == 0);
    assert(VKTest_GetEnAfterDouble() == false);
    assert(VKTest_IsAutoFixUndoActive() == false);
    st = saved;

    VKTest_SetLanguage(1);
    [NevikeyCore resetTyping];
    NSLog(@"  [PASS] All 10 audit regression tests (held BS, doubled-mark BS, auto-fix undo resync, scroll modifier, Tab AX & SmartSwitch)");
}

static void testPostTextAvoidsRecentAndHeldKeysAndPreservesSystemFlags() {
    VKTest_SetOtherInputLanguage(false);
    VKTest_SetFrontAppBrowser(false);
    VKTest_SetCachedAddressBar(false);
    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetSpotlightPID(0);
    VKTest_SetPerformLayoutCompat(0);
    VKTest_SetLanguage(1);
    VKTest_SetHeldKeyMaskOverride(true, 0);
    VKTest_SetDirtySyntheticFlagsOverride(0);
    VKTest_SetCaptureSyntheticEvents(true);

    SpotlightDeleteHandlingSimulator sim;
    sim.simulateSpotlightPills = false;

    // 1) All user-reported 'a' words: PostText must NEVER use KEY_A (0) or any recently pressed physical key
    struct WordCase {
        std::vector<CGKeyCode> keys;
        NSString* expected;
    };
    const WordCase cases[] = {
        {{KEY_C, KEY_H, KEY_A, KEY_W, KEY_C, KEY_S}, @"chắc"},
        {{KEY_C, KEY_H, KEY_A, KEY_A, KEY_C, KEY_S}, @"chấc"},
        {{KEY_L, KEY_A, KEY_F}, @"là"},
        {{KEY_M, KEY_A, KEY_F}, @"mà"},
        {{KEY_V, KEY_A, KEY_F, KEY_O}, @"vào"},
        {{KEY_V, KEY_A, KEY_O, KEY_F}, @"vào"},
        {{KEY_N, KEY_H, KEY_A, KEY_S}, @"nhá"},
        {{KEY_S, KEY_U, KEY_W, KEY_A, KEY_R}, @"sửa"},
    };
    for (const auto& wc : cases) {
        sim.reset();
        [NevikeyCore resetTyping];
        VKTest_ResetRecentPhysicalKeys();
        (void)VKTest_CopyCapturedSyntheticEvents();
        std::vector<CGKeyCode> pressedInWord;
        for (CGKeyCode kc : wc.keys) {
            pressedInWord.push_back(kc);
            if (sim.stepEvent(kc)) {
                CGKeyCode pk = VKTest_GetLastPostTextKeyCode();
                assert(pk != KEY_A);
                for (CGKeyCode prior : pressedInWord) {
                    assert(pk != prior);
                }
            }
        }
        assert([sim.text isEqualToString:wc.expected]);
    }

    // 2) 8-slot MRU saturation & >8-key rotation check:
    // 2a) Press first 6 pool keys before resetting Engine spelling, then 'a' + 'w' -> "ă" (8 total distinct MRU keys)
    VKTest_ResetRecentPhysicalKeys();
    const CGKeyCode mruPrefix[] = { KEY_Q, KEY_K, KEY_V, KEY_B, KEY_G, KEY_P };
    for (CGKeyCode kc : mruPrefix) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    sim.reset();
    [NevikeyCore resetTyping];
    (void)VKTest_CopyCapturedSyntheticEvents();
    assert(sim.stepEvent(KEY_A) == false);
    assert(sim.stepEvent(KEY_W) == true);
    assert([sim.text isEqualToString:@"ă"]);
    CGKeyCode mruPk = VKTest_GetLastPostTextKeyCode();
    const CGKeyCode forbidden[] = { KEY_Q, KEY_K, KEY_V, KEY_B, KEY_G, KEY_P, KEY_A, KEY_W };
    for (CGKeyCode f : forbidden) {
        assert(mruPk != f);
    }

    // 2b) Press 2 more keys (M, L) before 'a' + 'w' (10 total keys): Q and K rotate out of the 8-slot MRU, so PostText reclaims KEY_Q
    VKTest_ResetRecentPhysicalKeys();
    const CGKeyCode rotatePrefix[] = { KEY_Q, KEY_K, KEY_V, KEY_B, KEY_G, KEY_P, KEY_M, KEY_L };
    for (CGKeyCode kc : rotatePrefix) {
        CGEventRef ev = makeKeyDown(kc, 0, 0);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    sim.reset();
    [NevikeyCore resetTyping];
    (void)VKTest_CopyCapturedSyntheticEvents();
    assert(sim.stepEvent(KEY_A) == false);
    assert(sim.stepEvent(KEY_W) == true);
    assert([sim.text isEqualToString:@"ă"]);
    assert(VKTest_GetLastPostTextKeyCode() == KEY_Q);

    // 3) Layout compat (vPerformLayoutCompat == 1): MRU tracks physical hardware keycodes without double-recording compatKey
    VKTest_SetPerformLayoutCompat(1);
    VKTest_ResetRecentPhysicalKeys();
    struct RemapKey {
        CGKeyCode hwKey;
        UniChar ch;
    };
    const RemapKey compatPrefix[] = {
        {KEY_Q, 'd'}, {KEY_K, 'x'}, {KEY_V, 'q'}, {KEY_B, 'k'}, {KEY_G, 'y'}, {KEY_P, 'z'}
    };
    for (const auto& rk : compatPrefix) {
        CGEventRef ev = makeKeyDown(rk.hwKey, 0, 0);
        CGEventKeyboardSetUnicodeString(ev, 1, &rk.ch);
        VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
        CFRelease(ev);
    }
    sim.reset();
    [NevikeyCore resetTyping];
    (void)VKTest_CopyCapturedSyntheticEvents();
    // Physical KEY_M emits 'a', physical KEY_L emits 'w' -> 8 distinct physical keys (no half-capacity double push!)
    CGEventRef hwA = makeKeyDown(KEY_M, 0, 0);
    UniChar uA = 'a';
    CGEventKeyboardSetUnicodeString(hwA, 1, &uA);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, hwA) == hwA);
    CFRelease(hwA);
    CGEventRef hwW = makeKeyDown(KEY_L, 0, 0);
    UniChar uW = 'w';
    CGEventKeyboardSetUnicodeString(hwW, 1, &uW);
    assert(VKTest_InvokeEventCallback(kCGEventKeyDown, hwW) == NULL);
    CFRelease(hwW);
    NSArray<NSString*>* compatEmitted = VKTest_CopyCapturedSyntheticEvents();
    assert([compatEmitted containsObject:@"TEXT:ă"]);
    CGKeyCode compatPk = VKTest_GetLastPostTextKeyCode();
    const CGKeyCode compatForbidden[] = { KEY_Q, KEY_K, KEY_V, KEY_B, KEY_G, KEY_P, KEY_M, KEY_L };
    for (CGKeyCode f : compatForbidden) {
        assert(compatPk != f);
    }
    assert(compatPk == KEY_N);
    VKTest_SetPerformLayoutCompat(0);

    // 4) Autorepeat retention in MRU & held-Backspace mid-word "chắc"
    VKTest_ResetRecentPhysicalKeys();
    CGEventRef repQ = makeKeyDown(KEY_Q, 0, 1);
    VKTest_InvokeEventCallback(kCGEventKeyDown, repQ);
    CFRelease(repQ);
    sim.reset();
    [NevikeyCore resetTyping];
    (void)VKTest_CopyCapturedSyntheticEvents();
    assert(sim.stepEvent(KEY_L) == false);
    assert(sim.stepEvent(KEY_A) == false);
    assert(sim.stepEvent(KEY_F) == true);
    assert([sim.text isEqualToString:@"là"]);
    assert(VKTest_GetLastPostTextKeyCode() != KEY_Q);

    sim.reset();
    [NevikeyCore resetTyping];
    VKTest_ResetRecentPhysicalKeys();
    (void)VKTest_CopyCapturedSyntheticEvents();
    NSString* heldChac = sim.typeEvents({
        {KEY_C, 0, 0}, {KEY_H, 0, 0}, {KEY_A, 0, 0}, {KEY_W, 0, 0},
        {KEY_G, 0, 0}, {KEY_G, 0, 0}, {KEY_DELETE, 0, 0}, {KEY_DELETE, 0, 1},
        {KEY_C, 0, 0}, {KEY_S, 0, 0}
    });
    assert([heldChac isEqualToString:@"chắc"]);
    assert(VKTest_GetLastPostTextKeyCode() != KEY_A);
    assert(VKTest_GetLastPostTextKeyCode() != KEY_S);

    // 5) Held-key fallback Loop 2 (all 12 primary pool keys + KEY_A held) and Loop 3 (all 26 letters held)
    const uint64_t poolHeldMask = (1ULL << KEY_Q) | (1ULL << KEY_K) | (1ULL << KEY_V) | (1ULL << KEY_B) |
                                  (1ULL << KEY_G) | (1ULL << KEY_P) | (1ULL << KEY_M) | (1ULL << KEY_L) |
                                  (1ULL << KEY_N) | (1ULL << KEY_C) | (1ULL << KEY_T) | (1ULL << KEY_H) |
                                  (1ULL << KEY_A);
    VKTest_SetHeldKeyMaskOverride(true, poolHeldMask);
    sim.reset();
    [NevikeyCore resetTyping];
    VKTest_ResetRecentPhysicalKeys();
    (void)VKTest_CopyCapturedSyntheticEvents();
    assert(sim.stepEvent(KEY_L) == false);
    assert(sim.stepEvent(KEY_A) == false);
    assert(sim.stepEvent(KEY_F) == true);
    assert([sim.text isEqualToString:@"là"]);
    CGKeyCode fallbackPk = VKTest_GetLastPostTextKeyCode();
    assert(fallbackPk != KEY_A && fallbackPk != KEY_F);
    assert(fallbackPk < 64 && ((poolHeldMask & (1ULL << fallbackPk)) == 0));

    const CGKeyCode allLetters[] = {
        KEY_A, KEY_B, KEY_C, KEY_D, KEY_E, KEY_F, KEY_G, KEY_H, KEY_I, KEY_J, KEY_K, KEY_L, KEY_M,
        KEY_N, KEY_O, KEY_P, KEY_Q, KEY_R, KEY_S, KEY_T, KEY_U, KEY_V, KEY_W, KEY_X, KEY_Y, KEY_Z
    };
    uint64_t allLettersMask = 0;
    for (CGKeyCode kc : allLetters) {
        assert(kc < 64);
        allLettersMask |= (1ULL << kc);
    }
    VKTest_SetHeldKeyMaskOverride(true, allLettersMask);
    sim.reset();
    [NevikeyCore resetTyping];
    VKTest_ResetRecentPhysicalKeys();
    (void)VKTest_CopyCapturedSyntheticEvents();
    assert(sim.stepEvent(KEY_L) == false);
    assert(sim.stepEvent(KEY_A) == false);
    assert(sim.stepEvent(KEY_F) == true);
    assert([sim.text isEqualToString:@"là"]);
    CGKeyCode loop3Pk = VKTest_GetLastPostTextKeyCode();
    assert(loop3Pk == KEY_Q);

    // 6) Native macOS CGEventFlags parity check (SkyLight / AppKit NSEvent / HIToolbox Carbon)
    VKTest_SetHeldKeyMaskOverride(true, 0);
    const CGEventFlags kAllDirtyFlags = 0x01FFFFFFULL;

    // 6a) Exhaustive 0..255 non-modifier keycode parity against live CGEventCreateKeyboardEvent (ANSI/ISO host layout)
    CGEventSourceRef cleanSrc = CGEventSourceCreate(kCGEventSourceStatePrivate);
    assert(cleanSrc != NULL);
    int checkedNonModifierKeycodes = 0;
    for (int kc = 0; kc < 256; kc++) {
        @autoreleasepool {
            CGEventRef cleanDown = CGEventCreateKeyboardEvent(cleanSrc, (CGKeyCode)kc, true);
            CGEventRef cleanUp = CGEventCreateKeyboardEvent(cleanSrc, (CGKeyCode)kc, false);
            assert(cleanDown != NULL && cleanUp != NULL);
            if (CGEventGetType(cleanDown) != kCGEventKeyDown) {
                CFRelease(cleanDown);
                CFRelease(cleanUp);
                continue;
            }
            assert(CGEventGetType(cleanUp) == kCGEventKeyUp);
            checkedNonModifierKeycodes++;

            CGEventRef dirtyDown = CGEventCreateKeyboardEvent(cleanSrc, (CGKeyCode)kc, true);
            CGEventRef dirtyUp = CGEventCreateKeyboardEvent(cleanSrc, (CGKeyCode)kc, false);
            assert(dirtyDown != NULL && dirtyUp != NULL);
            CGEventSetFlags(dirtyDown, CGEventGetFlags(dirtyDown) | kAllDirtyFlags);
            CGEventSetFlags(dirtyUp, CGEventGetFlags(dirtyUp) | kAllDirtyFlags);

            CGEventSetFlags(dirtyDown, VKTest_ComputeSanitizedSyntheticFlags(dirtyDown, (CGKeyCode)kc, 0));
            CGEventSetFlags(dirtyUp, VKTest_ComputeSanitizedSyntheticFlags(dirtyUp, (CGKeyCode)kc, 0));

            assert(CGEventGetFlags(dirtyDown) == CGEventGetFlags(cleanDown));
            assert(CGEventGetFlags(dirtyUp) == CGEventGetFlags(cleanUp));
            assert((CGEventGetFlags(dirtyDown) & kCGEventFlagMaskNonCoalesced) == 0);
            assert((CGEventGetFlags(dirtyUp) & kCGEventFlagMaskNonCoalesced) == 0);

            NSEvent* cleanNsDown = [NSEvent eventWithCGEvent:cleanDown];
            NSEvent* dirtyNsDown = [NSEvent eventWithCGEvent:dirtyDown];
            NSEvent* cleanNsUp = [NSEvent eventWithCGEvent:cleanUp];
            NSEvent* dirtyNsUp = [NSEvent eventWithCGEvent:dirtyUp];
            assert(cleanNsDown != nil && dirtyNsDown != nil);
            assert(cleanNsUp != nil && dirtyNsUp != nil);
            assert(dirtyNsDown.modifierFlags == cleanNsDown.modifierFlags);
            assert(dirtyNsUp.modifierFlags == cleanNsUp.modifierFlags);

            EventRef cleanCarbonDown = NULL, dirtyCarbonDown = NULL;
            EventRef cleanCarbonUp = NULL, dirtyCarbonUp = NULL;
            assert(CreateEventWithCGEvent(NULL, cleanDown, kEventAttributeNone, &cleanCarbonDown) == noErr);
            assert(CreateEventWithCGEvent(NULL, dirtyDown, kEventAttributeNone, &dirtyCarbonDown) == noErr);
            assert(CreateEventWithCGEvent(NULL, cleanUp, kEventAttributeNone, &cleanCarbonUp) == noErr);
            assert(CreateEventWithCGEvent(NULL, dirtyUp, kEventAttributeNone, &dirtyCarbonUp) == noErr);

            UInt32 cleanCarbonDownMods = 0, dirtyCarbonDownMods = 0;
            UInt32 cleanCarbonUpMods = 0, dirtyCarbonUpMods = 0;
            assert(GetEventParameter(cleanCarbonDown, kEventParamKeyModifiers, typeUInt32, NULL, sizeof(UInt32), NULL, &cleanCarbonDownMods) == noErr);
            assert(GetEventParameter(dirtyCarbonDown, kEventParamKeyModifiers, typeUInt32, NULL, sizeof(UInt32), NULL, &dirtyCarbonDownMods) == noErr);
            assert(GetEventParameter(cleanCarbonUp, kEventParamKeyModifiers, typeUInt32, NULL, sizeof(UInt32), NULL, &cleanCarbonUpMods) == noErr);
            assert(GetEventParameter(dirtyCarbonUp, kEventParamKeyModifiers, typeUInt32, NULL, sizeof(UInt32), NULL, &dirtyCarbonUpMods) == noErr);
            assert(dirtyCarbonDownMods == cleanCarbonDownMods);
            assert(dirtyCarbonUpMods == cleanCarbonUpMods);

            ReleaseEvent(cleanCarbonDown);
            ReleaseEvent(dirtyCarbonDown);
            ReleaseEvent(cleanCarbonUp);
            ReleaseEvent(dirtyCarbonUp);
            CFRelease(dirtyUp);
            CFRelease(dirtyDown);
            CFRelease(cleanUp);
            CFRelease(cleanDown);
        }
    }
    CFRelease(cleanSrc);
    assert(checkedNonModifierKeycodes == 246);

    // 6b) Real PostText & SendBackspace under maximally dirty initial flags (0x01FFFFFF)
    VKTest_SetDirtySyntheticFlagsOverride(kAllDirtyFlags);

    sim.reset();
    [NevikeyCore resetTyping];
    VKTest_ResetRecentPhysicalKeys();
    (void)VKTest_CopyCapturedSyntheticEvents();
    assert(sim.stepEvent(KEY_L) == false);
    assert(sim.stepEvent(KEY_A) == false);
    assert(sim.stepEvent(KEY_F) == true);
    assert([sim.text isEqualToString:@"là"]);
    assert(VKTest_GetLastSendKeyCode() == KEY_DELETE);
    assert(VKTest_GetLastSendKeyDownFlags() == 0x20000000ULL);
    assert(VKTest_GetLastSendKeyUpFlags() == 0x20000000ULL);
    assert(VKTest_GetLastPostTextDownFlags() == 0x20000000ULL);
    assert(VKTest_GetLastPostTextUpFlags() == 0x20000000ULL);

    // 6c) Real SendNavigationKey (Spotlight DeleteSpotlightCompletionSafe) under dirty flags
    int savedSpotMode = VKTest_GetSpotlightMode();
    VKTest_SetSpotlightMode(2); // Always V
    VKTest_SetSpotlightFocused(true, true);
    assert(VKTest_CurrentDeleteStrategy() == 2);
    SpotlightDeleteHandlingSimulator spotSim;
    spotSim.simulateSpotlightPills = true;
    [NevikeyCore resetTyping];
    VKTest_ResetRecentPhysicalKeys();
    (void)VKTest_CopyCapturedSyntheticEvents();
    assert([spotSim.typeKeys({{KEY_D, 0}, {KEY_D, 0}}) isEqualToString:@"đ"]);
    assert(VKTest_GetPrevSendNavKeyCode() == KEY_LEFT);
    assert(VKTest_GetPrevSendNavDownFlags() == (0x20000000ULL | kCGEventFlagMaskNumericPad | kCGEventFlagMaskSecondaryFn));
    assert(VKTest_GetPrevSendNavUpFlags() == (0x20000000ULL | kCGEventFlagMaskNumericPad | kCGEventFlagMaskSecondaryFn));
    assert(VKTest_GetLastSendNavKeyCode() == (CGKeyCode)kVK_ForwardDelete);
    assert(VKTest_GetLastSendNavDownFlags() == (0x20000000ULL | kCGEventFlagMaskSecondaryFn));
    assert(VKTest_GetLastSendNavUpFlags() == (0x20000000ULL | kCGEventFlagMaskSecondaryFn));
    VKTest_SetSpotlightFocused(false, false);
    VKTest_SetSpotlightMode(savedSpotMode);
    VKTest_SetLanguage(1);

    // 6d) Real SendKeyCode(_keycode, _flag) control-break cases under dirty flags:
    //     preserves paired device bits and key-intrinsic flags while stripping 0x100 and orphan device bits
    struct ControlBreakCase {
        CGKeyCode key;
        CGEventFlags callerFlags;
        CGEventFlags expectedFlags;
    };
    const ControlBreakCase ctrlCases[] = {
        {
            KEY_RETURN,
            kCGEventFlagMaskShift | NX_DEVICELSHIFTKEYMASK | kCGEventFlagMaskNonCoalesced,
            0x20000000ULL | kCGEventFlagMaskShift | NX_DEVICELSHIFTKEYMASK
        },
        {
            KEY_RETURN,
            kCGEventFlagMaskShift | NX_DEVICERSHIFTKEYMASK | NX_DEVICELCMDKEYMASK,
            0x20000000ULL | kCGEventFlagMaskShift | NX_DEVICERSHIFTKEYMASK
        },
        {
            KEY_RETURN,
            kCGEventFlagMaskAlphaShift | NX_ALPHASHIFT_STATELESS_MASK | NX_DEVICE_ALPHASHIFT_STATELESS_MASK | kCGEventFlagMaskNonCoalesced,
            0x20000000ULL | kCGEventFlagMaskAlphaShift | NX_ALPHASHIFT_STATELESS_MASK | NX_DEVICE_ALPHASHIFT_STATELESS_MASK
        },
        {
            KEY_ENTER,
            kCGEventFlagMaskNumericPad | kCGEventFlagMaskNonCoalesced,
            0x20000000ULL | kCGEventFlagMaskNumericPad
        },
        {
            KEY_ENTER,
            kCGEventFlagMaskShift | NX_DEVICELSHIFTKEYMASK,
            0x20000000ULL | kCGEventFlagMaskNumericPad | kCGEventFlagMaskShift | NX_DEVICELSHIFTKEYMASK
        },
    };
    for (const auto& cc : ctrlCases) {
        [NevikeyCore resetTyping];
        VKTest_ResetRecentPhysicalKeys();
        (void)VKTest_CopyCapturedSyntheticEvents();
        const CGKeyCode howKeys[] = { KEY_H, KEY_O, KEY_W };
        for (CGKeyCode kc : howKeys) {
            CGEventRef ev = makeKeyDown(kc, 0, 0);
            VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
            CFRelease(ev);
        }
        CGEventRef brk = makeKeyDown(cc.key, cc.callerFlags, 0);
        assert(VKTest_InvokeEventCallback(kCGEventKeyDown, brk) == NULL);
        CFRelease(brk);
        assert(VKTest_GetLastSendKeyCode() == cc.key);
        assert(VKTest_GetLastSendKeyDownFlags() == cc.expectedFlags);
        assert(VKTest_GetLastSendKeyUpFlags() == cc.expectedFlags);
    }

    // Wrong-spelling control-break restores ("cáb" -> "casb" + SendKeyCode) exercise Control/Command/Alternate L/R
    // device masks (including non-contiguous NX_DEVICERCTLKEYMASK = 0x2000) and Globe/Fn (🌐⌃↩) preservation
    const ControlBreakCase wrongSpellCtrlCases[] = {
        {
            KEY_RETURN,
            kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | NX_DEVICELCTLKEYMASK | kCGEventFlagMaskNonCoalesced,
            0x20000000ULL | kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | NX_DEVICELCTLKEYMASK
        },
        {
            KEY_RETURN,
            kCGEventFlagMaskControl | NX_DEVICERCTLKEYMASK | NX_DEVICELSHIFTKEYMASK,
            0x20000000ULL | kCGEventFlagMaskControl | NX_DEVICERCTLKEYMASK
        },
        {
            KEY_TAB,
            kCGEventFlagMaskCommand | NX_DEVICELCMDKEYMASK | NX_DEVICERALTKEYMASK,
            0x20000000ULL | kCGEventFlagMaskCommand | NX_DEVICELCMDKEYMASK
        },
        {
            KEY_TAB,
            kCGEventFlagMaskCommand | NX_DEVICERCMDKEYMASK | kCGEventFlagMaskNonCoalesced,
            0x20000000ULL | kCGEventFlagMaskCommand | NX_DEVICERCMDKEYMASK
        },
        {
            KEY_ESC,
            kCGEventFlagMaskAlternate | NX_DEVICELALTKEYMASK | NX_DEVICERCMDKEYMASK,
            0x20000000ULL | kCGEventFlagMaskAlternate | NX_DEVICELALTKEYMASK
        },
        {
            KEY_ESC,
            kCGEventFlagMaskAlternate | NX_DEVICERALTKEYMASK | NX_DEVICELCTLKEYMASK,
            0x20000000ULL | kCGEventFlagMaskAlternate | NX_DEVICERALTKEYMASK
        },
    };
    for (const auto& wc : wrongSpellCtrlCases) {
        [NevikeyCore resetTyping];
        VKTest_ResetRecentPhysicalKeys();
        (void)VKTest_CopyCapturedSyntheticEvents();
        const CGKeyCode cabKeys[] = { KEY_C, KEY_A, KEY_S, KEY_B };
        for (CGKeyCode kc : cabKeys) {
            CGEventRef ev = makeKeyDown(kc, 0, 0);
            VKTest_InvokeEventCallback(kCGEventKeyDown, ev);
            CFRelease(ev);
        }
        CGEventRef brk = makeKeyDown(wc.key, wc.callerFlags, 0);
        assert(VKTest_InvokeEventCallback(kCGEventKeyDown, brk) == NULL);
        CFRelease(brk);
        assert(VKTest_GetLastSendKeyCode() == wc.key);
        assert(VKTest_GetLastSendKeyDownFlags() == wc.expectedFlags);
        assert(VKTest_GetLastSendKeyUpFlags() == wc.expectedFlags);
    }

    // Verify helper preserves paired device bits alongside intrinsic arrow flags while stripping 0x100 & orphan bits
    CGEventRef cleanLeft = CGEventCreateKeyboardEvent(NULL, KEY_LEFT, true);
    assert(cleanLeft != NULL);
    CGEventSetFlags(cleanLeft, 0x20000000ULL | kAllDirtyFlags);
    CGEventFlags computedLeftFlags = VKTest_ComputeSanitizedSyntheticFlags(
        cleanLeft,
        KEY_LEFT,
        kCGEventFlagMaskShift | NX_DEVICELSHIFTKEYMASK | NX_DEVICERALTKEYMASK | kCGEventFlagMaskNonCoalesced);
    assert(computedLeftFlags == (0x20000000ULL | kCGEventFlagMaskNumericPad | kCGEventFlagMaskSecondaryFn |
                                 kCGEventFlagMaskShift | NX_DEVICELSHIFTKEYMASK));
    CFRelease(cleanLeft);

    VKTest_SetDirtySyntheticFlagsOverride(0);

    // 7) Browser Omnibox (DeleteAfterEmptyChar) and UndoAutoFixWithBackspace PostText safety
    VKTest_SetFrontAppBrowser(true);
    VKTest_SetCachedAddressBar(true);
    sim.reset();
    [NevikeyCore resetTyping];
    VKTest_ResetRecentPhysicalKeys();
    (void)VKTest_CopyCapturedSyntheticEvents();
    NSString* omniboxChac = sim.typeKeys({ {KEY_C, 0}, {KEY_H, 0}, {KEY_A, 0}, {KEY_W, 0}, {KEY_C, 0}, {KEY_S, 0} });
    assert([omniboxChac isEqualToString:@"chắc"]);
    assert(VKTest_GetLastPostTextKeyCode() != KEY_A && VKTest_GetLastPostTextKeyCode() != KEY_S);
    VKTest_SetFrontAppBrowser(false);
    VKTest_SetCachedAddressBar(false);

    sim.reset();
    [NevikeyCore resetTyping];
    VKTest_ResetRecentPhysicalKeys();
    (void)VKTest_CopyCapturedSyntheticEvents();
    assert(sim.stepEvent(KEY_H) == false);
    assert(sim.stepEvent(KEY_O) == false);
    assert(sim.stepEvent(KEY_W) == true); // emits TEXT:ơ ("hơ")
    assert(VKTest_GetLastPostTextKeyCode() != KEY_A && VKTest_GetLastPostTextKeyCode() != KEY_W);
    assert(sim.stepEvent(KEY_SPACE) == true); // auto-restores "how ", activating UndoAutoFixWithBackspace
    assert(VKTest_IsAutoFixUndoActive() == true);
    assert(VKTest_GetLastPostTextKeyCode() != KEY_A && VKTest_GetLastPostTextKeyCode() != KEY_SPACE);
    assert(sim.stepEvent(KEY_DELETE) == true); // UndoAutoFixWithBackspace emits TEXT:hơ
    assert([sim.text isEqualToString:@"hơ"]);
    assert(VKTest_GetLastPostTextKeyCode() != KEY_A && VKTest_GetLastPostTextKeyCode() != KEY_DELETE && VKTest_GetLastPostTextKeyCode() != KEY_SPACE);

    VKTest_SetHeldKeyMaskOverride(false, 0);
    VKTest_SetCaptureSyntheticEvents(false);
    VKTest_ResetRecentPhysicalKeys();
    [NevikeyCore resetTyping];
    NSLog(@"  [PASS] PostText avoids KEY_A/recent/held keys on fast 'a' words and preserves synthetic system flags");
}

int main() {
    @autoreleasepool {
        [NSApplication sharedApplication];
        testAutorepeatHoldInVMode();
        testStrictEnglishModeNeverAutoSwitches();
        testVModeNeverAutoSwitchesToE();
        testHotkeysAndRepeatSuppression();
        testExcludedAppsAndWineMatching();
        testAXAddressBarAndLayoutCompat();
        testBrowserOmniboxClassificationAndDeleteStrategy();
        testSpotlightModesAndOverrides();
        testSpotlightVietnameseDeletionAndSyncEntry();
        testDualSpotlightProcessesAndBackspacePillResync();
        testMemoryAndNullGuards();
        testOtherInputLanguageStrictBlocking();
        testEventDrivenTapRecoveryWithoutWatchdog();
        testZeroPollingFocusAndSpotlightGuards();
        testAuditBugFixes();
        testSoundSourceFiveFeaturesAndPEIcons();
        testAllTenAuditFixes();
        testPostTextAvoidsRecentAndHeldKeysAndPreservesSystemFlags();
    }
    return 0;
}
