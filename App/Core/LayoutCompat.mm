#import "LayoutCompat.h"
#import "Engine.h"
#import <string.h>

namespace NevikeyLayoutCompat {

static int16_t sAsciiToKeyCode[128];
static dispatch_once_t sAsciiTableOnce;

static void InitAsciiToKeyCodeTable(void) {
    memset(sAsciiToKeyCode, -1, sizeof(sAsciiToKeyCode));
    // Number row
    sAsciiToKeyCode['`'] = 50; sAsciiToKeyCode['~'] = 50;
    sAsciiToKeyCode['1'] = 18; sAsciiToKeyCode['!'] = 18;
    sAsciiToKeyCode['2'] = 19; sAsciiToKeyCode['@'] = 19;
    sAsciiToKeyCode['3'] = 20; sAsciiToKeyCode['#'] = 20;
    sAsciiToKeyCode['4'] = 21; sAsciiToKeyCode['$'] = 21;
    sAsciiToKeyCode['5'] = 23; sAsciiToKeyCode['%'] = 23;
    sAsciiToKeyCode['6'] = 22; sAsciiToKeyCode['^'] = 22;
    sAsciiToKeyCode['7'] = 26; sAsciiToKeyCode['&'] = 26;
    sAsciiToKeyCode['8'] = 28; sAsciiToKeyCode['*'] = 28;
    sAsciiToKeyCode['9'] = 25; sAsciiToKeyCode['('] = 25;
    sAsciiToKeyCode['0'] = 29; sAsciiToKeyCode[')'] = 29;
    sAsciiToKeyCode['-'] = 27; sAsciiToKeyCode['_'] = 27;
    sAsciiToKeyCode['='] = 24; sAsciiToKeyCode['+'] = 24;
    // First row
    sAsciiToKeyCode['q'] = 12; sAsciiToKeyCode['w'] = 13; sAsciiToKeyCode['e'] = 14; sAsciiToKeyCode['r'] = 15;
    sAsciiToKeyCode['t'] = 17; sAsciiToKeyCode['y'] = 16; sAsciiToKeyCode['u'] = 32; sAsciiToKeyCode['i'] = 34;
    sAsciiToKeyCode['o'] = 31; sAsciiToKeyCode['p'] = 35; sAsciiToKeyCode['['] = 33; sAsciiToKeyCode['{'] = 33;
    sAsciiToKeyCode[']'] = 30; sAsciiToKeyCode['}'] = 30; sAsciiToKeyCode['\\'] = 42; sAsciiToKeyCode['|'] = 42;
    // Second row
    sAsciiToKeyCode['a'] = 0;  sAsciiToKeyCode['s'] = 1;  sAsciiToKeyCode['d'] = 2;  sAsciiToKeyCode['f'] = 3;
    sAsciiToKeyCode['g'] = 5;  sAsciiToKeyCode['h'] = 4;  sAsciiToKeyCode['j'] = 38; sAsciiToKeyCode['k'] = 40;
    sAsciiToKeyCode['l'] = 37; sAsciiToKeyCode[';'] = 41; sAsciiToKeyCode[':'] = 41; sAsciiToKeyCode['\''] = 39;
    sAsciiToKeyCode['"'] = 39;
    // Third row
    sAsciiToKeyCode['z'] = 6;  sAsciiToKeyCode['x'] = 7;  sAsciiToKeyCode['c'] = 8;  sAsciiToKeyCode['v'] = 9;
    sAsciiToKeyCode['b'] = 11; sAsciiToKeyCode['n'] = 45; sAsciiToKeyCode['m'] = 46;
    sAsciiToKeyCode[','] = 43; sAsciiToKeyCode['<'] = 43; sAsciiToKeyCode['.'] = 47; sAsciiToKeyCode['>'] = 47;
    sAsciiToKeyCode['/'] = 44; sAsciiToKeyCode['?'] = 44;
}

static bool IsEnglishLangTag(NSString* lang) {
    if (![lang isKindOfClass:[NSString class]] || lang.length == 0) return false;
    NSString* lower = lang.lowercaseString;
    return [lower isEqualToString:@"en"] || [lower hasPrefix:@"en-"] || [lower hasPrefix:@"en_"];
}

static bool IsExplicitEnglishLayoutID(NSString* sid) {
    return [sid isEqualToString:@"com.apple.keylayout.ABC"] ||
           [sid isEqualToString:@"com.apple.keylayout.US"];
}

bool IsOtherInputLanguage(CFStringRef sourceID, CFStringRef sourceType, CFArrayRef languages) {
    if (!sourceType || CFStringCompare(sourceType, kTISTypeKeyboardLayout, 0) != kCFCompareEqualTo) {
        return true;
    }
    NSString* sid = (__bridge NSString*)sourceID;
    if ([sid isKindOfClass:[NSString class]] && IsExplicitEnglishLayoutID(sid)) {
        return false;
    }
    if (!languages || CFArrayGetCount(languages) == 0) {
        return true;
    }
    id primary = (__bridge id)CFArrayGetValueAtIndex(languages, 0);
    return !IsEnglishLangTag((NSString*)primary);
}

int ConvertKeyStringToKeyCode(NSString* keyString, CGKeyCode fallback) {
    if (keyString.length == 0) return fallback;
    dispatch_once(&sAsciiTableOnce, ^{ InitAsciiToKeyCodeTable(); });
    unichar c = [keyString characterAtIndex:0];
    if (c >= 'A' && c <= 'Z') c += 32;
    if (c < 128 && sAsciiToKeyCode[c] >= 0) {
        return sAsciiToKeyCode[c];
    }
    return fallback;
}

CGKeyCode MapUnshiftedKeyFromLayout(const UCKeyboardLayout* keyboardLayout, CGKeyCode fallback) {
    if (!keyboardLayout) return fallback;
    dispatch_once(&sAsciiTableOnce, ^{ InitAsciiToKeyCodeTable(); });
    UInt32 deadKeyState = 0;
    UniChar chars[4];
    UniCharCount actualLen = 0;
    OSStatus err = UCKeyTranslate(keyboardLayout,
                                  (UInt16)fallback,
                                  kUCKeyActionDown,
                                  0,
                                  LMGetKbdType(),
                                  kUCKeyTranslateNoDeadKeysBit,
                                  &deadKeyState,
                                  4,
                                  &actualLen,
                                  chars);
    if (err == noErr && actualLen > 0) {
        UniChar c = chars[0];
        if (c >= 'A' && c <= 'Z') c += 32;
        if (c < 128 && sAsciiToKeyCode[c] >= 0) {
            return (CGKeyCode)sAsciiToKeyCode[c];
        }
    }
    return fallback;
}

CGKeyCode LayoutCompatUnshiftedKeyCode(CGKeyCode fallback) {
    if (![NSThread isMainThread]) return fallback;
    TISInputSourceRef layoutSource = TISCopyCurrentKeyboardLayoutInputSource();
    if (!layoutSource) return fallback;
    CGKeyCode result = fallback;
    CFDataRef layoutData = (CFDataRef)TISGetInputSourceProperty(layoutSource, kTISPropertyUnicodeKeyLayoutData);
    if (layoutData) {
        const UCKeyboardLayout* keyboardLayout = (const UCKeyboardLayout*)CFDataGetBytePtr(layoutData);
        result = MapUnshiftedKeyFromLayout(keyboardLayout, fallback);
    }
    CFRelease(layoutSource);
    return result;
}

CGKeyCode FastConvertEventToKeyboardLayoutCompatKeyCode(CGEventRef keyEvent, CGKeyCode fallback) {
    if (!keyEvent) return fallback;
    dispatch_once(&sAsciiTableOnce, ^{ InitAsciiToKeyCodeTable(); });
    CGEventFlags flags = CGEventGetFlags(keyEvent);
    bool hasNonShiftMods = (flags & (kCGEventFlagMaskAlternate | kCGEventFlagMaskControl | kCGEventFlagMaskCommand)) != 0;
    UniChar chars[4];
    UniCharCount len = 0;
    if (!hasNonShiftMods) {
        CGEventKeyboardGetUnicodeString(keyEvent, 4, &len, chars);
        if (len > 0) {
            UniChar c = chars[0];
            if (c >= 'A' && c <= 'Z') c += 32;
            if (c < 128 && sAsciiToKeyCode[c] >= 0) {
                return (CGKeyCode)sAsciiToKeyCode[c];
            }
        }
    }
    return LayoutCompatUnshiftedKeyCode(fallback);
}

void UpdateLayoutCompatState(int* outPerformLayoutCompat, bool* outOtherInputLanguage) {
    bool otherLang = false;
    TISInputSourceRef currentSrc = TISCopyCurrentKeyboardInputSource();
    if (currentSrc) {
        CFStringRef curSid = (CFStringRef)TISGetInputSourceProperty(currentSrc, kTISPropertyInputSourceID);
        CFStringRef sourceType = (CFStringRef)TISGetInputSourceProperty(currentSrc, kTISPropertyInputSourceType);
        CFArrayRef languages = (CFArrayRef)TISGetInputSourceProperty(currentSrc, kTISPropertyInputSourceLanguages);
        otherLang = IsOtherInputLanguage(curSid, sourceType, languages);
        CFRelease(currentSrc);
    } else {
        otherLang = true;
    }
    if (outOtherInputLanguage) {
        *outOtherInputLanguage = otherLang;
    }
    if (!outPerformLayoutCompat) return;
    if (otherLang) {
        *outPerformLayoutCompat = 0;
        return;
    }

    TISInputSourceRef layoutSrc = TISCopyCurrentKeyboardLayoutInputSource();
    NSString* sid = layoutSrc ? (__bridge NSString*)TISGetInputSourceProperty(layoutSrc, kTISPropertyInputSourceID) : nil;
    static NSSet<NSString*>* qwerty = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        qwerty = [NSSet setWithArray:@[
            @"com.apple.keylayout.US",
            @"com.apple.keylayout.ABC",
            @"com.apple.keylayout.USInternational-PC",
            @"com.apple.keylayout.British",
            @"com.apple.keylayout.British-PC",
            @"com.apple.keylayout.Australian",
            @"com.apple.keylayout.Canadian",
            @"com.apple.keylayout.Irish",
            @"com.apple.keylayout.NewZealand",
            @"com.apple.keylayout.ABC-India",
            @"com.apple.keylayout.USExtended"
        ]];
    });
    *outPerformLayoutCompat = (sid == nil || [qwerty containsObject:sid]) ? 0 : 1;
    if (layoutSrc) CFRelease(layoutSrc);
}

} // namespace NevikeyLayoutCompat
