#import <Foundation/Foundation.h>
#import <Carbon/Carbon.h>
#import "NevikeyCore.h"

#if defined(DEBUG) || defined(TESTING)

#ifdef __cplusplus
extern "C" {
#endif

// Language & Auto-Restore State
int VKTest_GetLanguage(void);
void VKTest_SetLanguage(int lang);
int VKTest_GetAutoSwitchRequest(void);
void VKTest_SetAutoSwitchRequest(int req);
void VKTest_ApplyAutoSwitchToEnglish(int correctedCount, bool atWordBreak);
void VKTest_ApplySmartSwitch(void);
void VKTest_SetSwitchKeyStatus(int status);
int VKTest_GetSwitchKeyStatus(void);
bool VKTest_GetEnAfterDouble(void);

// Event Tap, Focus & Undo State
int64_t VKTest_GetNevikeyEventTag(void);
bool VKTest_GetFocusMayHaveChanged(void);
void VKTest_SetFocusMayHaveChanged(bool changed);
void VKTest_OnFocusChanged(void);
void VKTest_FrontmostAppChangedForApp(NSRunningApplication* app);
void VKTest_SetAutoFixUndoActive(bool active, int removeCount, NSString* text, int language);
bool VKTest_IsAutoFixUndoActive(void);
CGEventRef VKTest_InvokeEventCallback(CGEventType type, CGEventRef event);
int VKTest_ComputeBackspaceCount(bool addressBar, int extCode, int rawBackspaceCount, bool* outEmitEmpty);

// Wine & Excluded Apps
bool VKTest_WineMatchesExcludedPaths(pid_t pid, NSString* cwd, NSSet<NSString*>* excludedPaths);
bool VKTest_FrontAppMatchesExcludedForState(NSString* appId, NSString* displayName, NSString* path, NSString* wineExe, bool isWine, pid_t pid, NSSet<NSString*>* excludedSet);
bool VKTest_FrontAppMatchesExcludedWithCwd(NSString* appId, NSString* displayName, NSString* path, NSString* wineExe, bool isWine, pid_t pid, NSString* cwd, NSSet<NSString*>* excludedSet);
NSString* VKTest_GetProcessCWD(pid_t pid);

// Browser Address Bar AX Checks
bool VKTest_IsBrowserAddressBar(void);
bool VKTest_IsBrowserAddressBarRole(CFStringRef role, bool inWebContent);
bool VKTest_IsAXWebContentElement(AXUIElementRef element);
bool VKTest_IsWebContentFromAncestorRoles(NSArray<NSString*>* ancestorRoles, bool hasStartTextMarker);
void VKTest_SetFrontAppBrowser(bool isBrowser);
void VKTest_SetCachedAddressBar(bool isAddressBar);
void VKTest_RefreshFocusAccessibilityState(void);
dispatch_queue_t VKTest_AXFocusQueue(void);

// Spotlight Mode & Focus
void VKTest_SetSpotlightMode(int mode);
int VKTest_GetSpotlightMode(void);
void VKTest_SetSystemLanguageOverride(int langOverride);
int VKTest_GetSystemPreferredSpotlightLanguage(void);
void VKTest_SetSpotlightFocused(bool focused, bool isTextField);
bool VKTest_IsSpotlightFocused(void);
bool VKTest_ShouldUseSpotlightCompletionDelete(void);
int VKTest_CurrentDeleteStrategy(void);
bool VKTest_ShouldUseAutocompleteWorkaround(void);
bool VKTest_IsSpotlightBundleID(NSString* bundleId);

// Hotkey & Layout Compat
bool VKTest_HandleHotkeyFlagsChanged(CGEventFlags flags);
bool VKTest_IsOtherInputLanguage(NSString* sourceID, NSString* sourceType, NSArray<NSString*>* languages);
void VKTest_SetOtherInputLanguage(bool other);
bool VKTest_GetOtherInputLanguage(void);
int ConvertKeyStringToKeyCode(NSString* keyString, CGKeyCode fallback);
CGKeyCode FastConvertEventToKeyboardLayoutCompatKeyCode(CGEventRef keyEvent, CGKeyCode fallback);
CGKeyCode VKTest_MapUnshiftedKeyFromLayout(CFDataRef layoutData, CGKeyCode fallback);
void VKTest_SetPerformLayoutCompat(int enabled);
int VKTest_GetPerformLayoutCompat(void);

// EventTap Port Recovery & Observers
void VKTest_AttachEventTapPort(CFMachPortRef port);
bool VKTest_HasActiveEventTapPort(void);
int VKTest_GetExternalInvalidationCount(void);
uint64_t VKTest_GetAXGeneration(void);
void VKTest_SetSpotlightPID(pid_t pid);
void VKTest_SetSpotlightSlotPID(int slot, pid_t pid);
void VKTest_SetSpotlightTextBeforeCaretOverride(NSString* text);
void VKTest_SetSpotlightOnScreenOverride(int overrideVal);
bool VKTest_InspectFocusedIsSpotlight(void);
id VKTest_GetInputSourceChangeObserver(void);
id VKTest_GetWakeObserver(void);
void VKTest_SetCaptureSyntheticEvents(bool enabled);
NSArray<NSString*>* VKTest_CopyCapturedSyntheticEvents(void);

// PostText Virtual Key Selection & Synthetic Event Flags
CGKeyCode VKTest_GetLastPostTextKeyCode(void);
CGEventFlags VKTest_GetLastPostTextDownFlags(void);
CGEventFlags VKTest_GetLastPostTextUpFlags(void);
CGKeyCode VKTest_GetLastSendKeyCode(void);
CGEventFlags VKTest_GetLastSendKeyDownFlags(void);
CGEventFlags VKTest_GetLastSendKeyUpFlags(void);
CGKeyCode VKTest_GetPrevSendNavKeyCode(void);
CGEventFlags VKTest_GetPrevSendNavDownFlags(void);
CGEventFlags VKTest_GetPrevSendNavUpFlags(void);
CGKeyCode VKTest_GetLastSendNavKeyCode(void);
CGEventFlags VKTest_GetLastSendNavDownFlags(void);
CGEventFlags VKTest_GetLastSendNavUpFlags(void);
CGEventFlags VKTest_ComputeSanitizedSyntheticFlags(CGEventRef ev, CGKeyCode key, CGEventFlags callerFlags);
void VKTest_ResetRecentPhysicalKeys(void);
void VKTest_SetHeldKeyMaskOverride(bool active, uint64_t mask);
void VKTest_SetDirtySyntheticFlagsOverride(CGEventFlags dirtyFlags);

#ifdef __cplusplus
}
#endif

#endif
