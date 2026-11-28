//
//  Engine.h
//  Nevikey (based on OpenKey)
//
//  Created by Tuyen on 1/18/19.
//  Copyright © 2019 Tuyen Mai. All rights reserved.
//  Modified by Tony Dinh (Vikey) and for Nevikey, 2026. Licensed under GPL-3.0.
//

#ifndef Engine_h
#define Engine_h

#include <locale>

#include "DataType.h"
#include "Vietnamese.h"
#include "SmartSwitchKey.h"

#define GET_SWITCH_KEY(data) (data & 0xFF)
#define HAS_CONTROL(data) ((data & 0x100) ? 1 : 0)
#define HAS_OPTION(data) ((data & 0x200) ? 1 : 0)
#define HAS_COMMAND(data) ((data & 0x400) ? 1 : 0)
#define HAS_SHIFT(data) ((data & 0x800) ? 1 : 0)
#define GET_BOOL(data) (data ? 1 : 0)
#define HAS_BEEP(data) (data & 0x8000)

//define these variable in your application
//API
/*
 * 0: English
 * 1: Vietnamese
 */
extern int vLanguage;

/*
 * first 8 bit: keycode
 * bit 8: Control on/off
 * bit 9: Option on/off
 * bit 10: Command on/off
 */
extern int vSwitchKeyStatus;

/**
 * 0: No
 * 1: Yes
 */
extern int vCheckSpelling;

/*
 * 0: òa, úy
 * 1: oà uý
*/
extern int vUseModernOrthography;

/**
 * Work together with vCheckSpelling
 * 0: No
 * 1: Yes
 *
 */
extern int vRestoreIfWrongSpelling;

/*
 * Fix recommend browser's address, excel,...
 * 0: No
 * 1: Yes
 */

/**
 * auto switch language when switch app
 * 0: No
 * 1: Yes
 */
extern int vUseSmartSwitchKey;

/**
 * 0: No; 1: Yes
 * Turn off Vietnamese when typing in another language.
 */
extern int vOtherLanguage;

/**
 * Auto switch language from typing behavior (Telex family only).
 * 0: No; 1: Yes
 */
extern int vAutoSwitchByTyping;

/**
 * Set by the engine when a keystroke should switch the language:
 * -1: no request, 0: switch to English, 1: switch to Vietnamese.
 * The platform layer applies it after sending the key's output, then resets it to -1.
 */
extern int vAutoSwitchRequest;

/**
 * What was on screen before the last automatic correction (engine character data),
 * so the platform can put it back when the user immediately presses the switch hotkey.
 */
extern Uint32 vAutoSwitchUndoData[MAX_BUFF];
extern int vAutoSwitchUndoCount;

/** Forget look-back and Backspace word history on context/language reset. */
void vAutoSwitchForget();

/** Teencode spelling: z/dz for d, open "ie"/"oy", k after i/ư. On (1) by default. Defined in Engine.cpp. */
extern int vTeencode;

/**
 * Call at the end of the first English word after a doubled tone key switched to English.
 * keys: the letters typed since the switch. When the word with both presses of the key is not
 * English but the word with one is ("mixx" -> "mix"), fills the hook state (code vRestore) with
 * the fixed word and returns true. Always forgets the pending switch.
 */
bool vAutoSwitchFixDoubledKey(const Uint32* keys, const int& count);

/**
 * Undo a mid-word doubled-tone English switch when Backspace deletes the second mark press.
 * Rebuilds the preceding word in the live session; returns true and fills HookState (vWillProcess)
 * when the rebuilt word needs screen replacement (e.g. "tiees" + BS -> "tiê"), or false when the
 * physical Backspace alone leaves the right plain characters on screen (e.g. "tas" + BS -> "ta").
 */
bool vAutoSwitchUndoDoubledKeyOnBackspace();

/** Score (10·log10 per million) of the word these letters type: English as typed, or Vietnamese as
 *  typed in Telex (any tone order). -1000 when it isn't a word. rendered: the word's characters. */
int vAutoSwitchWordScore(const int& vietnamese, const char* letters, Uint16* rendered, int* renderedLen);

/**
 * Call this function first to receive data pointer
 */
void* vKeyInit();

/**
 * Convert engine character to real character
 */
Uint32 getCharacterCode(const Uint32& data);

/**
 * MAIN entry point for each key
 * event: mouse or keyboard event
 * state: additional state for event
 * data: key code
 * isCaps: caplock is on or shift key is pressing
 * otherControlKey: ctrl, option,... is pressing
 */
void vKeyHandleEvent(const vKeyEvent& event,
                     const vKeyEventState& state,
                     const Uint16& data,
                     const Uint8& capsStatus=0,
                     const bool& otherControlKey=false);

/**
 * Start a new word
 */
void startNewSession();

/**
 * Resynchronize the current word session from the precomposed UTF-16 word
 * immediately preceding the caret (e.g. after Spotlight swallows or applies a physical Backspace).
 */
bool vKeySyncCurrentWordFromUTF16(const Uint16* chars, int count, bool capsLock = false, bool wordStartOk = true);

/**
 * reset spelling value
 */
void vSetCheckSpelling();

/**
 * reset replay cache
 */
void vResetReplayCache();

#endif /* Engine_h */
