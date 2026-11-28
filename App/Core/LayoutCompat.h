#pragma once

#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>

namespace NevikeyLayoutCompat {

bool IsOtherInputLanguage(CFStringRef _Nullable sourceID, CFStringRef _Nullable sourceType, CFArrayRef _Nullable languages);
int ConvertKeyStringToKeyCode(NSString* _Nullable keyString, CGKeyCode fallback);
CGKeyCode MapUnshiftedKeyFromLayout(const UCKeyboardLayout* _Nullable keyboardLayout, CGKeyCode fallback);
CGKeyCode LayoutCompatUnshiftedKeyCode(CGKeyCode fallback);
CGKeyCode FastConvertEventToKeyboardLayoutCompatKeyCode(CGEventRef _Nullable keyEvent, CGKeyCode fallback);
void UpdateLayoutCompatState(int* _Nullable outPerformLayoutCompat, bool* _Nullable outOtherInputLanguage);

} // namespace NevikeyLayoutCompat
