//
//  Engine.cpp
//  Nevikey (based on OpenKey)
//
//  Created by Tuyen on 1/18/19.
//  Copyright © 2019 Tuyen Mai. All rights reserved.
//  Modified by Tony Dinh (Vikey) and for Nevikey, 2026. Licensed under GPL-3.0.
//
#include <iostream>
#include <algorithm>
#include "Engine.h"
#include <string.h>
#include <cmath>
#include <list>
#include "AutoSwitchData.h"
#include "BigramData.h"
#include <string>
#include <unordered_map>
#include <cstdio>

static vector<Uint8> _charKeyCode = {
    KEY_BACKQUOTE, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0, KEY_MINUS, KEY_EQUALS,
    KEY_LEFT_BRACKET, KEY_RIGHT_BRACKET, KEY_BACK_SLASH,
    KEY_SEMICOLON, KEY_QUOTE, KEY_COMMA, KEY_DOT, KEY_SLASH
};

static vector<Uint8> _breakCode = {
    KEY_ESC, KEY_TAB, KEY_ENTER, KEY_RETURN, KEY_LEFT, KEY_RIGHT, KEY_DOWN, KEY_UP, KEY_COMMA, KEY_DOT,
    KEY_SLASH, KEY_SEMICOLON, KEY_QUOTE, KEY_BACK_SLASH, KEY_MINUS, KEY_EQUALS, KEY_BACKQUOTE,
    KEY_LEFT_BRACKET, KEY_RIGHT_BRACKET
    // The engine always uses the macOS key codes (platforms/mac.h); every platform layer maps its own
    // codes to these (Windows: VK_* -> KEY_*, with Insert/Home/End/Delete/PgUp/PgDn sent as KEY_ESC).
};


//Telex keys: tones s f r x j, doubled a o e (circumflex), w (horn/breve), d (đ), z (remove tone)
static const Uint16 TelexKey[11] = {KEY_S, KEY_F, KEY_R, KEY_X, KEY_J, KEY_A, KEY_O, KEY_E, KEY_W, KEY_D, KEY_Z};

#define IS_KEY_Z(key) (TelexKey[10] == key)
#define IS_KEY_D(key) (TelexKey[9] == key)
#define IS_KEY_W(key) (TelexKey[8] == key)
#define IS_KEY_DOUBLE(key) (TelexKey[5] == key || TelexKey[6] == key || TelexKey[7] == key)
#define IS_KEY_S(key) (TelexKey[0] == key)
#define IS_KEY_F(key) (TelexKey[1] == key)
#define IS_KEY_R(key) (TelexKey[2] == key)
#define IS_KEY_X(key) (TelexKey[3] == key)
#define IS_KEY_J(key) (TelexKey[4] == key)

#define IS_MARK_KEY(keyCode) (keyCode == KEY_S || keyCode == KEY_F || keyCode == KEY_R || keyCode == KEY_J || keyCode == KEY_X)

#define VSI vowelStartIndex
#define VEI vowelEndIndex
#define VWSM vowelWillSetMark
#define hBPC HookState.backspaceCount
#define hNCC HookState.newCharCount
#define hCode HookState.code
#define hExt HookState.extCode
#define hData HookState.charData
#define GET getCharacterCode

//Data to sendback to main program
vKeyHookState HookState;

//private data
/**
 * data structure of each element in TypingWord (Uint64)
 * first 2 byte is character code or key code.
 * bit 16: has caps or not
 * bit 17: has tone ^ or not
 * bit 18: has tone w or not
 * bit 19 - > 23: has mark or not (Sắc, huyền, hỏi, ngã, nặng)
 * bit 24: is standalone key? (w, [, ])
 * bit 25: is character code or keyboard code; 1: character code; 0: keycode
 */
static Uint32 TypingWord[MAX_BUFF];
static Byte _index = 0;
static const size_t MAX_OVERFLOW_CHARS = MAX_BUFF * 4;
static vector<Uint32> _longWordHelper; //save the word when _index >= MAX_BUFF
static list<vector<Uint32>> _typingStates; //Aug 28th, 2019: typing helper, save long state of Typing word, can go back and modify the word
vector<Uint32> _typingStatesData;

/**
 * Use for restore key if invalid word
 */
static Uint32 KeyStates[MAX_BUFF];
//auto switch: keys Telex undid and dropped from the key states ("eee" -> "ee", "succeed"), and where each
//was, oldest first (each position counts the keys kept at that moment)
#define AS_MAX_DROPS 4
static int _asDropN = 0;
static int _asDropPos[AS_MAX_DROPS];
static Uint32 _asDropKey[AS_MAX_DROPS];
/** The keys as typed: the key states with the dropped keys put back. Returns how many. */
static int asStatesWithDrops(Uint32* full, const int& maxN);
static Byte _stateIndex = 0;
static bool _statesLost = false; //a word of more than MAX_BUFF keys: KeyStates lost its first keys

static bool tempDisableKey = false;
static bool isCorect = false;
static bool isChanged = false;
static Byte vowelCount = 0;
static Byte vowelStartIndex = 0;
static Byte vowelEndIndex = 0;
static Byte vowelWillSetMark = 0;
static int i, ii, iii;
static int j;
static int k, kk;
static int l;
static Uint16 keyForAEO;
static bool isCheckedGrammar;
static bool _isCaps = false;
static bool _isCapsLock = true;
static int _spaceCount = 0; //add: July 30th, 2019
static bool _isCharKeyCode;
static vector<Uint32> _specialChar;
static bool _useSpellCheckingBefore;

static const Uint16 _letterKeyCodes[26] = {
    KEY_A, KEY_B, KEY_C, KEY_D, KEY_E, KEY_F, KEY_G, KEY_H, KEY_I, KEY_J, KEY_K, KEY_L, KEY_M,
    KEY_N, KEY_O, KEY_P, KEY_Q, KEY_R, KEY_S, KEY_T, KEY_U, KEY_V, KEY_W, KEY_X, KEY_Y, KEY_Z
};

//function prototype
void findAndCalculateVowel(const bool& forGrammar=false);
void insertMark(const Uint32& markMask, const bool& canModifyFlag=true);
static void resetSessionKeepNav();
static void navForget();
static void asResetReplayCache();
static void resetEngineState();
static void asInitLetters();
static inline char asLetterOf(const Uint32& data);

void* vKeyInit() {
    resetEngineState();
    _isCapsLock = true;
    _useSpellCheckingBefore = vCheckSpelling;
    return &HookState;
}

bool isWordBreak(const vKeyEvent& event, const vKeyEventState& state, const Uint16& data) {
    if (event == vKeyEvent::Mouse)
        return true;
    for (i = 0; i < (int)_breakCode.size(); i++) {
        if (_breakCode[i] == data) {
            return true;
        }
    }
    return false;
}


void setKeyData(const Byte& index, const Uint16& keyCode, const bool& isCaps) {
    if (index < 0 || index >= MAX_BUFF)
        return;
    TypingWord[index] = keyCode | (isCaps ? CAPS_MASK : 0);
}

bool _spellingOK = false;
bool _spellingFlag = false;
bool _spellingVowelOK = false;
Byte _spellingEndIndex = 0;

/** Teencode spelling: chat forms count as Vietnamese so they aren't put back to their keys:
 *  z / dz for d ("zui zẻ", "zô", "dzô"), the open rimes "ie" ("bíe") and "oy" ("gòy"), and k after i or ư ("thík",
 *  "ừk"). Idea from VietTelex (MIT). */
int vTeencode = 1;   //on by default
#include "TeencodeData.h"
static bool _teenRule = false;   //this word is valid only by a teencode rule: kept at its end only if it's a known word
/** Is the word in TypingWord a known teencode word? (letters with ^ / +, tone digit last) */
static bool asTeenKnown() {
    asInitLetters();
    char w[MAX_BUFF * 2 + 2]; int n = 0; char tone = 0;
    for (int x = 0; x < _index && n < (int)sizeof(w) - 3; x++) {
        char c = asLetterOf(TypingWord[x]);
        if (!c) return false;
        w[n++] = c;
        if (TypingWord[x] & TONE_MASK) w[n++] = '^';
        if (TypingWord[x] & TONEW_MASK) w[n++] = '+';
        Uint32 m = TypingWord[x] & MARK_MASK;
        if (m) tone = m == MARK1_MASK ? '1' : m == MARK2_MASK ? '2' : m == MARK3_MASK ? '3' : m == MARK4_MASK ? '4' : '5';
    }
    if (tone) w[n++] = tone;
    w[n] = 0;
    int lo = 0, hi = kTeencodeCount - 1;
    while (lo <= hi) { int mid = (lo + hi) / 2; int c = strcmp(kTeencodeWords[mid], w); if (!c) return true; if (c < 0) lo = mid + 1; else hi = mid - 1; }
    return false;
}
static bool asTeencodeVowels(const int& from, const int& to) {
    if (!vTeencode || to - from != 2) return false;
    Uint16 a = CHR(from), b = CHR(from + 1);
    bool plainA = !(TypingWord[from] & (TONE_MASK | TONEW_MASK)), plainB = !(TypingWord[from + 1] & (TONE_MASK | TONEW_MASK));
    Uint32 mark = TypingWord[from] & MARK_MASK;
    //"oy" only plain or with huyền ("gòy" = rồi): "oxy" -> "õy", "boxy" -> "bõy" would hit English words
    return plainA && plainB && ((a == KEY_I && b == KEY_E) || (a == KEY_O && b == KEY_Y && (!mark || mark == MARK2_MASK)));
}

void checkSpelling(const bool& forceCheckVowel=false) {
    _teenRule = false;
    _spellingOK = false;
    _spellingVowelOK = true;
    _spellingEndIndex = _index;
    
    if (_spellingEndIndex > 0) {
        j = 0;
        //Check first consonant
        if (vTeencode && CHR(0) == KEY_Z) { j = 1; _teenRule = true; }                                                   //teencode: z = d
        else if (vTeencode && _spellingEndIndex > 1 && CHR(0) == KEY_D && CHR(1) == KEY_Z) { j = 2; _teenRule = true; }  //dz = d
        else if (IS_CONSONANT(CHR(0))) {
            for (i = 0; i < (int)_consonantTable.size(); i++) {
                _spellingFlag = false;
                if (_spellingEndIndex < _consonantTable[i].size())
                    _spellingFlag = true;
                for (j = 0; j < (int)_consonantTable[i].size(); j++) {
                    if (_spellingEndIndex > j &&
                        _consonantTable[i][j] != CHR(j)) {
                        _spellingFlag = true;
                        break;
                    }
                }
                if (_spellingFlag)
                    continue;
                
                break;
            }
            if (_spellingFlag) j = 0;
        }
        
        if (j == _spellingEndIndex){ //for "d" case
            _spellingOK = true;
        }
        
        //check next vowel
        k = j;
        VSI = k;
        //August 23rd, 2019: fix case "que't"
        if (k > 0 && k < _spellingEndIndex - 1 && CHR(VSI) == KEY_U && CHR(VSI - 1) == KEY_Q) {
            k = k + 1;
            j = k;
            VSI = k;
        } else if (_spellingEndIndex >= 3 && CHR(0) == KEY_G && CHR(1) == KEY_I && IS_CONSONANT(CHR(2))) {
            VSI = k = j = 1; //Sep 28th: fix gìn
        }
        for (l = 0; l < 3; l++) {
            if (k < _spellingEndIndex && !IS_CONSONANT(CHR(k))) {
                k++;
                VEI = k;
            }
        }
        if (k > j) { //has vowel,
            _spellingVowelOK = false;
            //check correct combined vowel
            if (k - j > 1 && forceCheckVowel) {
                auto vcIt = _vowelCombine.find(CHR(j));
                if (vcIt != _vowelCombine.end()) {
                    vector<vector<Uint32>>& vowelSet = vcIt->second;
                    for (l = 0; l < (int)vowelSet.size(); l++) {
                        _spellingFlag = false;
                        for (ii = 1; ii < (int)vowelSet[l].size(); ii++) {
                            if (j + ii - 1 < _spellingEndIndex && vowelSet[l][ii] != ((CHR(j + ii - 1) | (TypingWord[j + ii - 1] & TONEW_MASK) | (TypingWord[j + ii - 1] & TONE_MASK)))) {
                                _spellingFlag = true;
                                break;
                            }
                        }
                        if (_spellingFlag || (k < _spellingEndIndex && !vowelSet[l][0]) || (j + ii - 1 < _spellingEndIndex && !IS_CONSONANT(CHR(j + ii - 1))))
                            continue;
                        
                        _spellingVowelOK = true;
                        break;
                    }
                }
            } else if (!IS_CONSONANT(CHR(j))) {
                _spellingVowelOK = true;
            }
            if (!_spellingVowelOK && asTeencodeVowels(j, k) && k == _spellingEndIndex) { _spellingVowelOK = true; _teenRule = true; }   //bíe, gòy (open)
            
            //continue check last consonant
            for (ii = 0; ii < (int)_endConsonantTable.size(); ii++) {
                _spellingFlag = false;
   
                for (j = 0; j < (int)_endConsonantTable[ii].size(); j++) {
                    if (_spellingEndIndex > k+j &&
                        ((_endConsonantTable[ii][j] & 0xFF) != CHR(k + j) ||
                         ((_endConsonantTable[ii][j] & END_CONSONANT_MASK) && !vTeencode))) {
                        _spellingFlag = true;
                        break;
                    }
                }
                if (_spellingFlag)
                    continue;
                
                if (k + j >= _spellingEndIndex) {
                    if (_endConsonantTable[ii][0] & END_CONSONANT_MASK) {
                        _teenRule = true;
                    }
                    _spellingOK = true;
                    break;
                }
            }
            
            if (!_spellingOK && vTeencode && k + 1 == _spellingEndIndex && CHR(k) == KEY_K && k > 0 &&
                (CHR(k - 1) == KEY_I || (CHR(k - 1) == KEY_U && (TypingWord[k - 1] & TONEW_MASK))))
                { _spellingOK = true; _teenRule = true; }                                             //thík, ừk
            if (!_spellingOK && vTeencode && asTeencodeVowels(VSI, k) && k == _spellingEndIndex) { _spellingOK = true; _teenRule = true; }
            //limit: end consonant "ch", "t", "c", "p" can not use with "~", "`", "?"
            if (_spellingOK) {
                bool isStopCoda = false;
                if (_index >= 3 && CHR(_index-1) == KEY_H && CHR(_index-2) == KEY_C) {
                    isStopCoda = true;
                } else if (_index >= 2 && (CHR(_index-1) == KEY_C || CHR(_index-1) == KEY_P || CHR(_index-1) == KEY_T)) {
                    isStopCoda = true;
                }
                if (isStopCoda) {
                    for (int m = 0; m < _index; m++) {
                        Uint32 mark = TypingWord[m] & MARK_MASK;
                        if (mark && mark != MARK1_MASK && mark != MARK5_MASK) {
                            _spellingOK = false;
                            break;
                        }
                    }
                }
            }
        }
    } else {
        _spellingOK = true;
    }
    //the end of the word: a teencode-only spelling stays only if it's a known teencode word ("zero" isn't "zẻo")
    if (forceCheckVowel && _teenRule && _spellingOK && _spellingVowelOK && !asTeenKnown()) _spellingOK = false;
    tempDisableKey = !(_spellingOK && _spellingVowelOK);
    
    //cout<<"spelling vowel: "<<(_spellingVowelOK ? "OK": "Err")<<endl;
    //cout<<"spelling: "<<(_spellingOK ? "OK": "Err")<<endl<<endl;
}

void checkGrammar(const int& deltaBackSpace) {
    if (_index <= 1 || _index >= MAX_BUFF)
        return;
    
    findAndCalculateVowel(true);
    if (vowelCount == 0)
        return;
    
    isCheckedGrammar = false;
    
    l = VSI;
    
    //if N key for case: "thuơn", "ưoi", "ưom", "ưoc"
    if (_index >= 3) {
        for (i = _index-1; i >= 0; i--) {
            if (CHR(i) == KEY_N || CHR(i) == KEY_C || CHR(i) == KEY_I ||
                CHR(i) == KEY_M || CHR(i) == KEY_P || CHR(i) == KEY_T) {
                if (i - 2 >= 0 && CHR(i - 1) == KEY_O && CHR(i - 2) == KEY_U) {
                    if ((TypingWord[i-1] & TONEW_MASK) ^ (TypingWord[i-2] & TONEW_MASK)) {
                        TypingWord[i - 2] |= TONEW_MASK;
                        TypingWord[i - 1] |= TONEW_MASK;
                        isCheckedGrammar = true;
                        break;
                    }
                }
            }
        }
    }
    
    //check mark
    if (_index >= 2) {
        for (i = l; i <= VEI; i++) {
            if (TypingWord[i] & MARK_MASK) {
                Uint32 mark = TypingWord[i] & MARK_MASK;
                TypingWord[i] &= ~MARK_MASK;
                insertMark(mark, false);
                if (i != vowelWillSetMark)
                    isCheckedGrammar = true;
                break;
            }
        }
    }
    
    //re-arrange data to sendback
    if (isCheckedGrammar) {
        if (hCode ==vDoNothing)
            hCode = vWillProcess;
        hBPC = 0;
        
        for (i = _index - 1; i >= l; i--) {
            hBPC++;
            hData[_index - 1 - i] = GET(TypingWord[i]);
        }
        hNCC = hBPC;
        hBPC += deltaBackSpace;
        hExt = 4;
    }
}

void insertKey(const Uint16& keyCode, const bool& isCaps, const bool& isCheckSpelling=true) {
    if (_index >= MAX_BUFF) {
        if (_longWordHelper.size() >= MAX_OVERFLOW_CHARS) {
            _longWordHelper.erase(_longWordHelper.begin());
        }
        _longWordHelper.push_back(TypingWord[0]); //save long word
        //left shift
        for (iii = 0; iii < MAX_BUFF - 1; iii++) {
            TypingWord[iii] = TypingWord[iii + 1];
        }
        setKeyData(_index-1, keyCode, isCaps);
    } else {
        setKeyData(_index++, keyCode, isCaps);
    }
    
    if (vCheckSpelling && isCheckSpelling)
        checkSpelling();
    
    //allow d after consonant
    if (keyCode == KEY_D && _index - 2 >= 0 && IS_CONSONANT(CHR(_index - 2)))
        tempDisableKey = false;
}

/** Makes the typed keys match the word on screen again: the keys a person would type for TypingWord[0.._index)
 *  (letter, then its vowel key, the tone key last). After Backspace took a letter that was made from several keys
 *  ("có" ⌫ took o and s), the key list still had some of them, so the next key worked on a word that wasn't there
 *  ("có" ⌫ o gave "coo"). */
static bool asResyncStates(bool capsLock = false) {   //false: the keys couldn't be rebuilt for the whole word
    static const Uint16 toneKeys[5] = {KEY_S, KEY_F, KEY_R, KEY_X, KEY_J};
    Uint32 tone = 0, up = (_index > 1 || capsLock) ? CAPS_MASK : 0; int n = 0, x = 0;   //a lone capital without Caps Lock was likely Shift: "Oof" stays "Oof"
    for (int y = 0; y < _index; y++) up &= TypingWord[y];   //an all-caps word (Caps Lock): its vowel and tone keys were capitals too ("VIEEJT" gave "VIEeTj")
    for (; x < _index && n < MAX_BUFF - 3; x++) {
        Uint32 c = TypingWord[x];
        if (c & CHAR_CODE_MASK) return false;              //a character the keys can't rebuild: leave the list alone
        Uint32 caps = c & CAPS_MASK;
        KeyStates[n++] = CHR(x) | caps;
        if (c & TONE_MASK) KeyStates[n++] = CHR(x) | up;     //â ê ô đ: the letter twice
        if (c & TONEW_MASK) KeyStates[n++] = KEY_W | up;     //ă ơ ư
        if (c & MARK_MASK) tone = c & MARK_MASK;
    }
    if (tone) {
        int m = tone == MARK1_MASK ? 0 : tone == MARK2_MASK ? 1 : tone == MARK3_MASK ? 2 : tone == MARK4_MASK ? 3 : 4;
        KeyStates[n++] = toneKeys[m] | up;
    }
    _stateIndex = n;
    _asDropN = 0;
    return x == _index;                                    //false: the word was longer than the key list holds
}

void insertState(const Uint16& keyCode, const bool& isCaps) {
    if (_stateIndex >= MAX_BUFF) {
        _statesLost = true;
        //left shift
        for (iii = 0; iii < MAX_BUFF - 1; iii++) {
            KeyStates[iii] = KeyStates[iii + 1];
        }
        KeyStates[_stateIndex-1] = keyCode | (isCaps ? CAPS_MASK : 0);
    } else {
        KeyStates[_stateIndex++] = keyCode | (isCaps ? CAPS_MASK : 0);
    }
}

/** The word can be put back to its keys: KeyStates has all of them, and the apps can delete it (they send
 *  fewer than MAX_BUFF backspaces). A longer word stays as Telex made it (restoring it lost its first letter, or
 *  typed it twice). */
static bool wordFitsBuffer() { return !_statesLost && _index < MAX_BUFF; }

static const size_t MAX_TYPING_STATES = 128;

static void pushTypingState(const vector<Uint32>& state) {
    if (_typingStates.size() >= MAX_TYPING_STATES) {
        _typingStates.pop_front();
    }
    _typingStates.push_back(state);
}

void saveWord() {
    //save word history
    {
        if (_index > 0) {
            if (_longWordHelper.size() > 0) { //save long word first
                _typingStatesData.clear();
                for (i = 0; i < (int)_longWordHelper.size(); i++) {
                    if (i != 0 && i % MAX_BUFF == 0) { //save if overflow
                        pushTypingState(_typingStatesData);
                        _typingStatesData.clear();
                    }
                    _typingStatesData.push_back(_longWordHelper[i]);
                }
                pushTypingState(_typingStatesData);
                _longWordHelper.clear();
            }
            
            //save current word
            _typingStatesData.clear();
            for (i = 0; i < _index; i++) {
                _typingStatesData.push_back(TypingWord[i]);
            }
            pushTypingState(_typingStatesData);
        }
    }
}

void saveWord(const Uint32& keyCode, const int& count) {
    _typingStatesData.clear();
    for (i = 0; i < count; i++) {
        _typingStatesData.push_back(keyCode);
    }
    pushTypingState(_typingStatesData);
}

void saveSpecialChar() {
    _typingStatesData.clear();
    for (i = 0; i < (int)_specialChar.size(); i++) {
        _typingStatesData.push_back(_specialChar[i]);
    }
    pushTypingState(_typingStatesData);
    _specialChar.clear();
}

void restoreLastTypingState(bool capsLock = false) {
    if (_typingStates.size() > 0) {
        _typingStatesData = _typingStates.back();
        _typingStates.pop_back();
        if (_typingStatesData.size() > 0){
            if (_typingStatesData[0] == KEY_SPACE) {
                _spaceCount = (int)_typingStatesData.size();
                _index = 0;
            } else if (std::find(_charKeyCode.begin(), _charKeyCode.end(), (Uint16)_typingStatesData[0]) != _charKeyCode.end()) {
                _index = 0;
                _specialChar = _typingStatesData;
                if (vCheckSpelling) checkSpelling();
                else tempDisableKey = false;
            } else {
                memset(TypingWord, 0, sizeof(TypingWord));
                size_t copyLen = std::min(_typingStatesData.size(), (size_t)MAX_BUFF);
                for (i = 0; i < (int)copyLen; i++) {
                    TypingWord[i] = _typingStatesData[i];
                }
                _index = (Byte)copyLen;
                //the word is back after Backspace took the punctuation behind it ("việt." ⌫): its keys must come back
                //too, or a restore at the next space put back only the keys typed since ("việt." ⌫ "nam " gave "nam")
                _stateIndex = 0;
                _statesLost = !asResyncStates(capsLock);   //keys can't be rebuilt for the whole word: never restore it
                if (vCheckSpelling) checkSpelling();
                else tempDisableKey = false;
            }
        }
    }
}

static void resetSessionKeepNav() {
    memset(TypingWord, 0, sizeof(TypingWord));
    _asDropN = 0;
    _index = 0;
    hBPC = 0;
    hNCC = 0;
    tempDisableKey = false;
    _isCapsLock = true;
    _stateIndex = 0;
    _statesLost = false;
    _longWordHelper.clear();
}

void startNewSession() {
    navForget();
    resetSessionKeepNav();
}

void checkCorrectVowel(vector<vector<Uint16>>& charset, int& i, int& k, const Uint16& markKey) {
    //ignore "qu" case
    if (_index >= 2 && CHR(_index-1) == KEY_U && CHR(_index-2) == KEY_Q) {
        isCorect = false;
        return;
    }
    k = _index - 1;
    for (j = (int)charset[i].size() - 1; j >= 0; j--) {
        //teencode: the k / y entries marked END_CONSONANT_MASK count ("thík", "ừk", "gòy")
        bool teen = vTeencode && (charset[i][j] & END_CONSONANT_MASK) &&
                    (Uint16)(charset[i][j] & ~END_CONSONANT_MASK) == CHR(k) && (CHR(k) == KEY_K || (CHR(k) == KEY_Y && IS_KEY_F(markKey)));
        if (charset[i][j] != CHR(k) && !teen) {
            isCorect = false;
            return;
        }
        k--;
        if (k < 0)
            break;
    }
    
    //limit mark for end consonant: "c", "ch", "p", "t"
    if (isCorect && charset[i].size() > 1 && (IS_KEY_F(markKey) || IS_KEY_X(markKey) || IS_KEY_R(markKey))) {
        Uint16 lastKey = charset[i].back() & 0xFF;
        if (lastKey == KEY_C || lastKey == KEY_P || lastKey == KEY_T) {
            isCorect = false;
        } else if (charset[i].size() >= 2 && lastKey == KEY_H && (charset[i][charset[i].size() - 2] & 0xFF) == KEY_C) {
            isCorect = false;
        }
    }
    
    if (isCorect && k >= 0) {
        if (CHR(k) == CHR(k+1)) {
            isCorect = false;
        }
    }
}

Uint32 getCharacterCode(const Uint32& data) {
    int localCapsElem = (data & CAPS_MASK) ? 0 : 1;
    Uint32 localKey = data & CHAR_MASK;
    if (data & MARK_MASK) { //has mark
        if (localKey == KEY_D)
            return data;
        int localMarkElem = -2;
        switch (data & MARK_MASK) {
            case MARK1_MASK:
                localMarkElem = 0;
                break;
            case MARK2_MASK:
                localMarkElem = 2;
                break;
            case MARK3_MASK:
                localMarkElem = 4;
                break;
            case MARK4_MASK:
                localMarkElem = 6;
                break;
            case MARK5_MASK:
                localMarkElem = 8;
                break;
        }
        if (localMarkElem < 0)
            return data;
        localMarkElem += localCapsElem;
        
        switch (localKey) {
            case KEY_A:
            case KEY_O:
            case KEY_U:
            case KEY_E:
                if ((data & TONE_MASK) == 0 && (data & TONEW_MASK) == 0)
                    localMarkElem += 4;
                break;
        }
        
        if (data & TONE_MASK) {
            localKey |= TONE_MASK;
        } else if (data & TONEW_MASK) {
            localKey |= TONEW_MASK;
        }
        auto it = _unicodeTable.find(localKey);
        if (it == _unicodeTable.end() || localMarkElem < 0 || localMarkElem >= (int)it->second.size())
            return data; //not found
        
        return it->second[localMarkElem] | CHAR_CODE_MASK;
    } else { //doesn't has mark
        auto it = _unicodeTable.find(localKey);
        if (it == _unicodeTable.end())
            return data; //not found
        
        int idx = -1;
        if (data & TONE_MASK) {
            idx = localCapsElem;
        } else if (data & TONEW_MASK) {
            idx = localCapsElem + 2;
        } else {
            return data; //not found
        }
        if (idx < 0 || idx >= (int)it->second.size())
            return data;
        return it->second[idx] | CHAR_CODE_MASK;
    }
}

void findAndCalculateVowel(const bool& forGrammar) {
    vowelCount = 0;
    VSI = VEI = 0;
    for (iii = _index - 1; iii >= 0; iii--) {
        if (IS_CONSONANT(CHR(iii))) {
            if (vowelCount > 0)
                break;
        } else {  //is vowel
            if (vowelCount == 0)
                VEI = iii;
            if (!forGrammar) {
                if ((iii-1 >= 0 && (CHR(iii) == KEY_I && CHR(iii-1) == KEY_G)) ||
                    (iii-1 >= 0 && (CHR(iii) == KEY_U && CHR(iii-1) == KEY_Q))) {
                    break;
                }
            }
            VSI = iii;
            vowelCount++;
        }
    }
    //August 26th, 2019: don't count "u" at "q u" as a vowel
    if (VSI - 1 >= 0 && CHR(VSI) == KEY_U && CHR(VSI-1) == KEY_Q) {
        VSI++;
        vowelCount--;
    }
}

void removeMark() {
    findAndCalculateVowel(true);
    isChanged = false;
    if (_index > 0) {
        for (i = VSI; i <= VEI; i++) {
            if (TypingWord[i] & MARK_MASK) {
                TypingWord[i] &= ~MARK_MASK;
                isChanged = true;
            }
        }
    }
    if (isChanged) {
        hCode = vWillProcess;
        hBPC = 0;
        
        for (i = _index - 1; i >= VSI; i--) {
            hBPC++;
            hData[_index - 1 - i] = GET(TypingWord[i]);
        }
        hNCC = hBPC;
    } else {
        hCode = vDoNothing;
    }
}

bool canHasEndConsonant() {
    auto it = _vowelCombine.find(CHR(VSI));
    if (it == _vowelCombine.end())
        return false;
    const vector<vector<Uint32>>& vo = it->second;
    for (ii = 0; ii < (int)vo.size(); ii++) {
        kk = VSI;
        for (iii = 1; iii < (int)vo[ii].size(); iii++) {
            if (kk > VEI || ((CHR(kk) | (TypingWord[kk] & TONE_MASK) | (TypingWord[kk] & TONEW_MASK)) != vo[ii][iii])) {
                break;
            }
            kk++;
        }
        if (iii >= (int)vo[ii].size()) {
            return vo[ii][0] == 1;
        }
    }
    return false;
}

void handleModernMark() {
    if (vowelCount < 2 || VEI < 1) {
        VWSM = VEI;
        hBPC = (_index > VEI) ? (_index - VEI) : 0;
        return;
    }

    //default
    VWSM = VEI;
    hBPC = (_index - VEI);
    
    //rule 2
    if (vowelCount == 3 && ((CHR(VSI) == KEY_O && CHR(VSI+1) == KEY_A && CHR(VSI+2) == KEY_I) ||
                            (CHR(VSI) == KEY_O && CHR(VSI+1) == KEY_A && CHR(VSI+2) == KEY_O) ||
                            (CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_Y && CHR(VSI+2) == KEY_U) ||
                            (CHR(VSI) == KEY_O && CHR(VSI+1) == KEY_E && CHR(VSI+2) == KEY_O) ||
                            (CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_Y && CHR(VSI+2) == KEY_A))) {
        VWSM = VSI + 1;
        hBPC = _index - VWSM;
    } else if ((CHR(VSI) == KEY_O && CHR(VSI+1) == KEY_I) ||
               (CHR(VSI) == KEY_A && CHR(VSI+1) == KEY_I) ||
               (CHR(VSI)== KEY_U && CHR(VSI+1) == KEY_I) ) {
        
        VWSM = VSI;
        hBPC = _index - VWSM;
    } else if ((CHR(VEI-1) == KEY_A || CHR(VEI-1) == KEY_E) && CHR(VEI) == KEY_Y) {
        VWSM = VEI - 1;
        hBPC = (_index - VEI) + 1;
    } else if (CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_O) {
        VWSM = VSI + 1;
        hBPC = _index - VWSM;
    } else if (CHR(VSI+1) == KEY_O || CHR(VSI+1) == KEY_U) {
        VWSM = VEI - 1;
        hBPC = (_index - VEI) + 1;
    } else if (CHR(VSI) == KEY_O || CHR(VSI) == KEY_U) {
        VWSM = VEI;
        hBPC = (_index - VEI);
    }
    
    //rule 3.1
    if ((CHR(VSI) == KEY_I && CHR(VSI+1) == KEY_E && (TypingWord[VSI+1] & TONE_MASK)) ||
        (CHR(VSI) == KEY_Y && CHR(VSI+1) == KEY_E && (TypingWord[VSI+1] & TONE_MASK)) ||
        (CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_O && (TypingWord[VSI+1] & TONE_MASK)) ||
        ((CHR(VSI) == KEY_U && (TypingWord[VSI] & TONEW_MASK)) && (CHR(VSI+1) == KEY_O && (TypingWord[VSI+1] & TONEW_MASK)))){
        
        if (VSI+2 < _index) {
            if (CHR(VSI+2) == KEY_P || CHR(VSI+2) == KEY_T ||
                CHR(VSI+2) == KEY_M || CHR(VSI+2) == KEY_N ||
                CHR(VSI+2) == KEY_O || CHR(VSI+2) == KEY_U ||
                CHR(VSI+2) == KEY_I || CHR(VSI+2) == KEY_C ||
                (VSI+3 < _index && CHR(VSI+2) == KEY_C && CHR(VSI+3) == KEY_H) ||
                (VSI+3 < _index && CHR(VSI+2) == KEY_N && CHR(VSI+3) == KEY_H) ||
                (VSI+3 < _index && CHR(VSI+2) == KEY_N && CHR(VSI+3) == KEY_G)) {
                
                VWSM = VSI + 1;
                hBPC = _index - VWSM;
            } else {
                VWSM = VSI;
                hBPC = _index - VWSM;
            }
        } else {
            VWSM = VSI;
            hBPC = _index - VWSM;
        }
    }
    //rule 3.2
    else if ((CHR(VSI) == KEY_I && CHR(VSI+1) == KEY_A) ||
             (CHR(VSI) == KEY_Y && CHR(VSI+1) == KEY_A) ||
             (CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_A) ||
             (CHR(VSI) == KEY_U && (TypingWord[VSI+1] & ~CAPS_MASK) == (KEY_O | TONEW_MASK))){
        
        VWSM = VSI;
        hBPC = _index - VWSM;
    }
    
    //rule 4
    if (vowelCount == 2) {
        if (((CHR(VSI) == KEY_I) && (CHR(VSI+1) == KEY_A)) ||
            ((CHR(VSI) == KEY_I) && (CHR(VSI+1) == KEY_U)) ||
            ((CHR(VSI) == KEY_I) && (CHR(VSI+1) == KEY_O))) {
            
            if (VSI == 0 || (CHR(VSI-1) != KEY_G)) { //dont have G
                VWSM = VSI;
                hBPC = _index - VWSM;
            } else {
                VWSM = VSI + 1;
                hBPC = _index - VWSM;
            }
        } else if ((CHR(VSI) == KEY_U) && (CHR(VSI+1) == KEY_A)) {
            if (VSI == 0 || (CHR(VSI-1) != KEY_Q)) { //dont have Q
                if (VEI + 1 >= _index || !canHasEndConsonant()) {
                    VWSM = VSI;
                    hBPC = _index - VWSM;
                }
            } else {
                VWSM = VSI + 1;
                hBPC = _index - VWSM;
            }
        } else if ((CHR(VSI) == KEY_O) && (CHR(VSI+1) == KEY_O)) { //thoong
            VWSM = VEI;
            hBPC = _index - VWSM;
        }
    }
}

void handleOldMark() {
    if (vowelCount < 2 || VEI < 1) {
        VWSM = VEI;
        hBPC = (_index > VEI) ? (_index - VEI) : 0;
        hNCC = hBPC;
        return;
    }

    //default
    VWSM = VSI;
    hBPC = (_index - VWSM);
    
    //rule 2
    if (vowelCount == 3 || (VEI + 1 < _index && IS_CONSONANT(CHR(VEI + 1)) && canHasEndConsonant())) {
        VWSM = VSI + 1;
        hBPC = _index - VWSM;
    }
    
    //rule 3
    for (ii = VSI; ii <= VEI; ii++) {
        if ((CHR(ii) == KEY_E && TypingWord[ii] & TONE_MASK) || (CHR(ii) == KEY_O && TypingWord[ii] & TONEW_MASK)) {
            VWSM = ii;
            hBPC = _index - VWSM;
            break;
        }
    }
    
    hNCC = hBPC;
}

void insertMark(const Uint32& markMask, const bool& canModifyFlag) {
    vowelCount = 0;
    
    if (canModifyFlag)
        hCode = vWillProcess;
    hBPC = hNCC = 0;
    
    findAndCalculateVowel();
    VWSM = 0;
    
    //detect mark position
    if (vowelCount == 0) {
        if (IS_CONSONANT(CHR(VEI))) {
            hCode = vDoNothing;
            return;
        }
        VWSM = VEI;
        hBPC = (_index - VEI);
    } else if (vowelCount == 1) {
        VWSM = VEI;
        hBPC = (_index - VEI);
    } else { //vowel = 2 or 3
        if (vUseModernOrthography == 0)
            handleOldMark();
        else
            handleModernMark();
        if (vTeencode && vowelCount == 2 && CHR(VSI) == KEY_O && CHR(VEI) == KEY_Y && VEI == VSI + 1) {   //teencode "gòy": on the o
            VWSM = VSI;
            hBPC = _index - VWSM;
        }
        if (TypingWord[VEI] & TONE_MASK || TypingWord[VEI] & TONEW_MASK)
            vowelWillSetMark = VEI;
    }
    
    //send data
    kk = _index - 1 - VSI;
    //if duplicate same mark -> restore
    if (TypingWord[VWSM] & markMask) {
        
        TypingWord[VWSM] &= ~MARK_MASK;
        if (canModifyFlag)
            hCode = vRestore;
        for (ii = VSI; ii < _index; ii++) {
            TypingWord[ii] &= ~MARK_MASK;
            hData[kk--] = GET(TypingWord[ii]);
        }
        //_index = 0;
        tempDisableKey = true;
    } else {
        //remove other mark
        TypingWord[VWSM] &= ~MARK_MASK;
        
        //add mark
        TypingWord[VWSM] |= markMask;
        for (ii = VSI; ii < _index; ii++) {
            if (ii != VWSM) { //remove mark for other vowel
                TypingWord[ii] &= ~MARK_MASK;
            }
            hData[kk--] = GET(TypingWord[ii]);
        }
        
        hBPC = _index - VSI;
    }
    hNCC = hBPC;
}

void insertD(const Uint16& data, const bool& isCaps) {
    hCode = vWillProcess;
    hBPC = 0;
    for (ii = _index - 1; ii >= 0; ii--) {
        hBPC++;
        if (CHR(ii) == KEY_D) { //reverse unicode char
            if (TypingWord[ii] & TONE_MASK) {
                //restore and disable temporary
                hCode = vRestore;
                TypingWord[ii] &= ~TONE_MASK;
                hData[_index - 1 - ii] = GET(TypingWord[ii]);
                tempDisableKey = true;
                break;
            } else {
                TypingWord[ii] |= TONE_MASK;
                hData[_index - 1 - ii] = GET(TypingWord[ii]);
            }
            break;
        } else { //preresent old char
            hData[_index - 1 - ii] = GET(TypingWord[ii]);
        }
    }
    hNCC = hBPC;
}

void insertAOE(const Uint16& data, const bool& isCaps) {
    findAndCalculateVowel();
    
    //remove W tone
    for (ii = VSI; ii <= VEI; ii++) {
        TypingWord[ii] &= ~TONEW_MASK;
    }
    
    hCode = vWillProcess;
    hBPC = 0;
    
    for (ii = _index - 1; ii >= 0; ii--) {
        hBPC++;
        if (CHR(ii) == data) { //reverse unicode char
            if (TypingWord[ii] & TONE_MASK) {
                //restore and disable temporary
                hCode = vRestore;
                TypingWord[ii] &= ~TONE_MASK;
                hData[_index - 1 - ii] = GET(TypingWord[ii]);
                //_index = 0;
                if (data != KEY_O) //case thoòng
                    tempDisableKey = true;
                break;
            } else {
                TypingWord[ii] |= TONE_MASK;
                if (!IS_KEY_D(data))
                    TypingWord[ii] &= ~TONEW_MASK;
                hData[_index - 1 - ii] = GET(TypingWord[ii]);
                
            }
            break;
        } else { //preresent old char
            hData[_index - 1 - ii] = GET(TypingWord[ii]);
        }
    }
    hNCC = hBPC;
}

void insertW(const Uint16& data, const bool& isCaps) {
    findAndCalculateVowel();
    
    if (vowelCount > 1) {
        hBPC = _index - VSI;
        hNCC = hBPC;
        
        if ((TypingWord[VSI] & TONEW_MASK) || (TypingWord[VSI+1] & TONEW_MASK)) {
            //restore and disable temporary
            hCode = vRestore;
            
            for (ii = VSI; ii < _index; ii++) {
                TypingWord[ii] &= ~(TONE_MASK | TONEW_MASK);
                hData[_index - 1 - ii] = GET(TypingWord[ii]);
            }
            tempDisableKey = true;
        } else {
            hCode = vWillProcess;
            
            if ((CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_O)) {
                if (VSI - 2 >= 0 && CHR(VSI - 2) == KEY_T && CHR(VSI - 1) == KEY_H) {
                    TypingWord[VSI+1] |= TONEW_MASK;
                    if (VSI + 2 < _index && CHR(VSI+2) == KEY_N) {
                        TypingWord[VSI] |= TONEW_MASK;
                    }
                } else if (VSI - 1 >= 0 && CHR(VSI - 1) == KEY_Q) {
                    TypingWord[VSI+1] |= TONEW_MASK;
                } else {
                    TypingWord[VSI] |= TONEW_MASK;
                    TypingWord[VSI+1] |= TONEW_MASK;
                }
            } else if ((CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_A) ||
                       (CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_I) ||
                       (CHR(VSI) == KEY_U && CHR(VSI+1) == KEY_U) ||
                       (CHR(VSI) == KEY_O && CHR(VSI+1) == KEY_I)) {
                TypingWord[VSI] |= TONEW_MASK;
            } else if ((CHR(VSI) == KEY_I && CHR(VSI+1) == KEY_O) ||
                       (CHR(VSI) == KEY_O && CHR(VSI+1) == KEY_A)) {
                TypingWord[VSI+1] |= TONEW_MASK;
            } else {
                //don't do anything: keep TypingWord intact and let handleMainKey insertKey(data, isCaps)
                tempDisableKey = true;
                isChanged = false;
                hCode = vDoNothing;
                hBPC = 0;
                hNCC = 0;
            }
            
            if (hCode != vDoNothing) {
                for (ii = VSI; ii <= VEI; ii++) {
                    TypingWord[ii] &= ~TONE_MASK;
                }
                for (ii = VSI; ii < _index; ii++) {
                    hData[_index - 1 - ii] = GET(TypingWord[ii]);
                }
            }
        }
        
        return;
    }
    
    //remove ^ tone
    for (ii = VSI; ii <= VEI; ii++) {
        TypingWord[ii] &= ~TONE_MASK;
    }
    
    hCode = vWillProcess;
    hBPC = 0;
    
    for (ii = _index - 1; ii >= 0; ii--) {
        if (ii < VSI)
            break;
        hBPC++;
        switch (CHR(ii)) {
            case KEY_A:
            case KEY_U:
            case KEY_O:
                if (TypingWord[ii] & TONEW_MASK) {
                    //restore and disable temporary
                    hCode = vRestore;
                    TypingWord[ii] &= ~TONEW_MASK;
                    hData[_index - 1 - ii] = GET(TypingWord[ii]);
                    tempDisableKey = true;
                } else {
                    TypingWord[ii] |= TONEW_MASK;
                    TypingWord[ii] &= ~TONE_MASK;
                    hData[_index - 1 - ii] = GET(TypingWord[ii]);
                }
                break;
                
            default:
                hData[_index - 1 - ii] = GET(TypingWord[ii]);
                break;
        }
    }
    hNCC = hBPC;
}


void handleMainKey(const Uint16& data, const bool& isCaps) {
    //if is Z key, remove mark
    if (IS_KEY_Z(data)) {
        removeMark();
        if (!isChanged) {
            insertKey(data, isCaps);
        }
        return;
    }
    
    //if is D key
    if (IS_KEY_D(data)) {
        isCorect = false;
        isChanged = false;
        k = _index;
        for (i = 0; i < (int)_consonantD.size(); i++) {
            if (_index < _consonantD[i].size())
                continue;
            isCorect = true;
            checkCorrectVowel(_consonantD, i, k, data);
            
            //allow d after consonant
            if (!isCorect && _index - 2 >= 0 && CHR(_index-1) == KEY_D && IS_CONSONANT(CHR(_index-2))) {
                isCorect = true;
            }
            if (isCorect) {
                isChanged = true;
                insertD(data, isCaps);
                break;
            }
        }
    
        if (!isChanged) {
            insertKey(data, isCaps);
        }
        return;
    }
    
    //if is mark key
    if (IS_MARK_KEY(data)) {
        for (auto& vowelEntry : _vowelForMark) {
            vector<vector<Uint16>>& charset = vowelEntry.second;
            isCorect = false;
            isChanged = false;
            k = _index;
            for (l = 0; l < (int)charset.size(); l++) {
                if (_index < charset[l].size())
                    continue;
                isCorect = true;
                checkCorrectVowel(charset, l, k, data);

                if (isCorect) {
                    isChanged = true;
                    if (IS_KEY_S(data))
                        insertMark(MARK1_MASK);
                    else if (IS_KEY_F(data))
                        insertMark(MARK2_MASK);
                    else if (IS_KEY_R(data))
                        insertMark(MARK3_MASK);
                    else if (IS_KEY_X(data))
                        insertMark(MARK4_MASK);
                    else if (IS_KEY_J(data))
                        insertMark(MARK5_MASK);
                    break;
                }
            }

            if (isCorect) {
                break;
            }
        }

        if (!isChanged) {
            insertKey(data, isCaps);
        }

        return;
    }
    
    //check Vowel
    keyForAEO = data;
    vector<vector<Uint16>>& charset = _vowel[keyForAEO];
    isCorect = false;
    isChanged = false;
    k = _index;
    for (i = 0; i < (int)charset.size(); i++) {
        if (_index < charset[i].size())
            continue;
        isCorect = true;
        checkCorrectVowel(charset, i, k, data);
        
        if (isCorect) {
            isChanged = true;
            if (IS_KEY_DOUBLE(data)) {
                insertAOE(keyForAEO, isCaps);
            } else if (IS_KEY_W(data)) {
                insertW(keyForAEO, isCaps);
            }
            break;
        }
    }
    
    if (!isChanged) {
        insertKey(data, isCaps);
    }
}


static int asStatesWithDrops(Uint32* full, const int& maxN);
bool checkRestoreIfWrongSpelling(const int& handleCode) {
    if (!wordFitsBuffer()) return false;
    for (ii = 0; ii < _index; ii++) {
        if (!IS_CONSONANT(CHR(ii)) &&
            (TypingWord[ii] & MARK_MASK || TypingWord[ii] & TONE_MASK || TypingWord[ii] & TONEW_MASK)) {
            hCode = handleCode;
            hBPC = _index;
            hNCC = _stateIndex;
            for (i = 0; i < _stateIndex; i++) {
                TypingWord[i] = KeyStates[i];
                hData[_stateIndex - 1 - i] = TypingWord[i];
            }
            _index = _stateIndex;
            return true;
        }
    }
    return false;
}

static void asResetReplayCache();

void vSetCheckSpelling() {
    _useSpellCheckingBefore = vCheckSpelling;
    asResetReplayCache();
}


/*==========================================================================================================*/
/* Auto switch language from typing behavior.
 * Everything here runs only at a word break (or on a doubled mark key), never per letter, and
 * uses fixed tables compiled into the binary: no allocation, no file or system calls.
 *
 * Words are compared as a Telex-normalized ASCII key: circumflex -> doubled vowel (aa ee oo),
 * breve/horn -> letter + w (aw ow uw), đ -> dd, tone letter (s f r x j) at the end.
 * That makes the check independent of the code table and of old/new tone placement.
 */
#define AS_MISSING (-1000)
#define AS_KEY_LEN 40
//Scores are 10*log10(occurrences per million). When the keys read as a word in both languages,
//leave the current language only if the word in the current language is rare (below its floor)
//and the other reading is at least AS_PREFER points (AS_PREFER/10 orders of magnitude) more common.
#ifndef AS_PREFER
#define AS_PREFER 10
#endif
#ifndef AS_VN_FLOOR
#define AS_VN_FLOOR 10      //Vietnamese words used at least ~10 per million are never switched away from
#endif
#ifndef AS_EN_FLOOR
#define AS_EN_FLOOR 99      //no floor: a tie converts when the Vietnamese reading is AS_PREFER points more common
#endif

int vAutoSwitchRequest = -1;
Uint32 vAutoSwitchUndoData[MAX_BUFF];
int vAutoSwitchUndoCount = 0;

static char _asLetter[256];
static bool _asLetterReady = false;
static bool _asWordStartOk = true;   //the current word began after a space, Enter, Tab or a fresh start (not inside foo.bar or my_var)

/* Look-back: when a word confidently switches the language, the 1-2 words typed just before it
 * (separated by single spaces) are fixed too if they were ambiguous, e.g. "thí make" -> "this make".
 * An earlier word follows the switch unless its current reading is AS_LOOKBACK_MARGIN points more common. */
#ifndef AS_LOOKBACK_WORDS
#define AS_LOOKBACK_WORDS 2
#endif
#ifndef AS_PLAIN_MARGIN
#define AS_PLAIN_MARGIN 15    //"thí makes": the earlier word must read English ~30x more often than Vietnamese (this vs thí)
#endif
#ifndef AS_LOOKBACK_MARGIN
#define AS_LOOKBACK_MARGIN 10
#endif
struct AsWord {
    Uint32 raw[MAX_BUFF];   //keys as typed
    int rawCount;
    Uint32 shown[MAX_BUFF]; //what is on screen (engine character data)
    int shownCount;
    int en, vn;             //scores of the raw keys as English and of the Vietnamese reading
    bool lookbackOk;        //could follow a switch to English
    bool same;              //looks the same in both modes (nothing to fix)
};
static AsWord _asPrev[AS_LOOKBACK_WORDS];
static int _asPrevCount = 0;
static Uint32 _asDoubleKeys[MAX_BUFF];   //the keys of the word a doubled tone key switched to English, both presses last
static int _asDoubleCount = 0;
static int _asDoubleFirst = -1;      //where the first press is in _asDoubleKeys
static bool _asDoubleWordStartOk = true;
static bool _asDoubleCapsLock = false;

void vAutoSwitchForget() {
    navForget();
    asResetReplayCache();
    _asPrevCount = 0;
    _asWordStartOk = true;
    _asDoubleCount = 0;
    _asDoubleFirst = -1;
    _asDoubleWordStartOk = true;
    _asDoubleCapsLock = false;
    _spaceCount = 0;
    _specialChar.clear();
    _typingStates.clear();
}

static void asInitLetters() {
    if (_asLetterReady) return;
    memset(_asLetter, 0, sizeof(_asLetter));
    for (int n = 0; n < 26; n++) _asLetter[_letterKeyCodes[n] & 0xFF] = (char)('a' + n);
    _asLetterReady = true;
}

static inline char asLetterOf(const Uint32& data) {
    Uint32 code = data & CHAR_MASK;
    return code < 256 ? _asLetter[code] : 0;
}

static int asLookup(const char* words, const unsigned int* offsets, const signed char* scores, const int& count, const char* word) {
    int lo = 0, hi = count - 1;
    while (lo <= hi) {
        int mid = (lo + hi) >> 1;
        int c = strcmp(words + offsets[mid], word);
        if (c == 0) return scores[mid];
        if (c < 0) lo = mid + 1; else hi = mid - 1;
    }
    return AS_MISSING;
}

static inline int asVietnameseScore(const char* key) {
    if (strcmp(key, "uar") == 0) return 20;   //"ủa" (typed uar or ura): common everyday word, never an English acronym
    if (strcmp(key, "nums") == 0) return 32;  //"núm": keep in Vietnamese mode despite "nums" en=40 token in corpus
    int v = asLookup(kAutoSwitchVnWords, kAutoSwitchVnOffsets, kAutoSwitchVnScores, kAutoSwitchVnCount, key);
    if (v == AS_MISSING && vTeencode) {   //teencode on: its words count as Vietnamese with their own frequency
        if (strncmp(key, "ddeey", 5) == 0 && (key[5] == 0 || ((key[5] == 's' || key[5] == 'f' || key[5] == 'r' || key[5] == 'x' || key[5] == 'j') && key[6] == 0))) return 20;   //"đêy" ("đêy này")
        if (strncmp(key, "deey", 4) == 0 && (key[4] == 0 || ((key[4] == 's' || key[4] == 'f' || key[4] == 'r' || key[4] == 'x' || key[4] == 'j') && key[5] == 0))) return 15;    //"dêy"
        int lo = 0, hi = kTeencodeVnCount - 1;
        while (lo <= hi) { int mid = (lo + hi) >> 1; int c = strcmp(kTeencodeVnKeys[mid], key);
            if (!c) return kTeencodeVnScores[mid]; if (c < 0) lo = mid + 1; else hi = mid - 1; }
    }
    return v;
}

static inline int asEnglishScore(const char* word) {
    return asLookup(kAutoSwitchEnWords, kAutoSwitchEnOffsets, kAutoSwitchEnScores, kAutoSwitchEnCount, word);
}

/** Normalized key of the word in TypingWord; transformed = it has a tone, ^, w-horn/breve or đ. */
static bool asWordKey(char* out, bool& transformed) {
    transformed = false;
    if (_index == 0 || !wordFitsBuffer()) return false;
    int n = 0;
    char tone = 0;
    for (int x = 0; x < _index; x++) {
        Uint32 t = TypingWord[x];
        char c = asLetterOf(t);
        if (c == 0 || n + 3 >= AS_KEY_LEN) return false;
        out[n++] = c;
        if ((t & TONE_MASK) && (c == 'a' || c == 'e' || c == 'o' || c == 'd')) {
            out[n++] = c;
            transformed = true;
        } else if ((t & TONEW_MASK) && (c == 'a' || c == 'o' || c == 'u')) {
            out[n++] = 'w';
            transformed = true;
        }
        switch (t & MARK_MASK) {
            case MARK1_MASK: tone = 's'; break;
            case MARK2_MASK: tone = 'f'; break;
            case MARK3_MASK: tone = 'r'; break;
            case MARK4_MASK: tone = 'x'; break;
            case MARK5_MASK: tone = 'j'; break;
        }
    }
    if (tone) {
        out[n++] = tone;
        transformed = true;
    }
    out[n] = 0;
    return true;
}

/** Lowercase letters of raw key codes; false if any key isn't a letter. */
static bool asRawWord(const Uint32* keys, const int& count, char* out) {
    if (count <= 0 || count >= AS_KEY_LEN) return false;
    for (int x = 0; x < count; x++) {
        out[x] = asLetterOf(keys[x]);
        if (out[x] == 0) return false;
    }
    out[count] = 0;
    return true;
}

static inline bool asEnabled() {
    return vAutoSwitchByTyping;
}

// ---- Word pairs for ties ---------------------------------------------------------------------------------
// For a word that is a word both ways (bus/bú, been/bên), how often each reading follows the previous word
// in real text ("cho con bú" vs "the bus"), using the built-in bigram table.
#ifndef AS_BIGRAM_W
#define AS_BIGRAM_W 2.0f   //bigram weight tuned on validation split
#endif
static float _asBigramWeight = AS_BIGRAM_W;
static int _asBigramMin = 3;
struct AsBigramCacheEntry { char k[128]; int v; bool ok; };
static AsBigramCacheEntry s_bigramCache[8] = {};
static unsigned int s_bigramCacheHead = 0;

static int asBuiltInPair(const char* key) {
    for (int i = 0; i < 8; i++) {
        if (s_bigramCache[i].ok && strcmp(s_bigramCache[i].k, key) == 0) return s_bigramCache[i].v;
    }
    int lo = 0, hi = kBigramCount - 1;
    while (lo <= hi) {
        int mid = (lo + hi) / 2, c = strcmp(kBigramKeys + kBigramOffsets[mid], key);
        if (c == 0) {
            int res = (int)lround(exp2(kBigramLogCounts[mid] / 8.0));
            unsigned int idx = (s_bigramCacheHead++) & 7u;
            strncpy(s_bigramCache[idx].k, key, sizeof(s_bigramCache[idx].k) - 1);
            s_bigramCache[idx].k[sizeof(s_bigramCache[idx].k) - 1] = 0;
            s_bigramCache[idx].v = res;
            s_bigramCache[idx].ok = true;
            return res;
        }
        if (c < 0) lo = mid + 1; else hi = mid - 1;
    }
    unsigned int idx = (s_bigramCacheHead++) & 7u;
    strncpy(s_bigramCache[idx].k, key, sizeof(s_bigramCache[idx].k) - 1);
    s_bigramCache[idx].k[sizeof(s_bigramCache[idx].k) - 1] = 0;
    s_bigramCache[idx].v = 0;
    s_bigramCache[idx].ok = true;
    return 0;
}
static int asUtf8Buf(const Uint16* t, int n, char* out, int maxLen) {
    int p = 0;
    for (int i = 0; i < n && p < maxLen - 4; i++) {
        unsigned c = t[i];
        if (c < 0x80) out[p++] = (char)c;
        else if (c < 0x800) { out[p++] = (char)(0xC0 | c >> 6); out[p++] = (char)(0x80 | (c & 63)); }
        else { out[p++] = (char)(0xE0 | c >> 12); out[p++] = (char)(0x80 | ((c >> 6) & 63)); out[p++] = (char)(0x80 | (c & 63)); }
    }
    out[p] = 0;
    return p;
}
/** The word as it shows (lowercase): the letters, or their Vietnamese reading. */
static bool asSurfaceBuf(const char* letters, const bool& vietnamese, char* out, int maxLen) {
    if (!vietnamese) {
        strncpy(out, letters, maxLen - 1);
        out[maxLen - 1] = 0;
        return true;
    }
    Uint16 t[64];
    int n = 0;
    if (vAutoSwitchWordScore(1, letters, t, &n) <= AS_MISSING || n <= 0) return false;
    asUtf8Buf(t, n, out, maxLen);
    return true;
}

/** > 0: the Vietnamese reading follows prev more often, < 0: the English one (10 = 10x); 0: no data. */
static int asBigramVote(const char* prevLetters, const bool& prevVietnamese, const char* letters) {
    if (_asBigramWeight <= 0) return 0;
    char p[64], vn[64];
    if (!asSurfaceBuf(prevLetters, prevVietnamese, p, sizeof(p)) || !asSurfaceBuf(letters, true, vn, sizeof(vn))) return 0;
    char pairVn[128], pairEn[128];
    snprintf(pairVn, sizeof(pairVn), "%s\t%s", p, vn);
    snprintf(pairEn, sizeof(pairEn), "%s\t%s", p, letters);
    int cv = asBuiltInPair(pairVn), ce = asBuiltInPair(pairEn);
    if (cv + ce < _asBigramMin) return 0;
    double v = 10 * log10((cv + 0.5) / (ce + 0.5));
    if (v > 30) v = 30; if (v < -30) v = -30;
    return (int)lround(v * _asBigramWeight);
}

static void asRememberWord() {
#ifdef AS_NO_LOOKBACK
    _asPrevCount = 0; return;
#endif
    if (!asEnabled()) return;
    asInitLetters();
    AsWord w;
    w.lookbackOk = false;
    w.same = false;
    w.rawCount = _stateIndex;
    w.shownCount = _index;
    if (_stateIndex <= 0 || _index <= 0 || _stateIndex >= MAX_BUFF || _longWordHelper.size() > 0) { _asPrevCount = 0; return; }
    for (int x = 0; x < _stateIndex; x++) w.raw[x] = KeyStates[x];
    for (int x = 0; x < _index; x++) w.shown[x] = GET(TypingWord[x]);
    char word[AS_KEY_LEN], raw[AS_KEY_LEN];
    bool transformed = false;
    w.en = w.vn = AS_MISSING;
    if (_asWordStartOk && _stateIndex >= _index && asWordKey(word, transformed) && asRawWord(KeyStates, _stateIndex, raw)) {
        w.en = asEnglishScore(raw);
        if (transformed) {        //ambiguous: a real word both ways, and English not much rarer
            w.vn = asVietnameseScore(word);
            w.lookbackOk = w.en != AS_MISSING && w.vn != AS_MISSING && w.en >= w.vn - AS_LOOKBACK_MARGIN;
        } else {                  //looks the same in both modes: look-back passes through English-only words ("makes")
            w.lookbackOk = w.en != AS_MISSING && asVietnameseScore(raw) == AS_MISSING;
            w.same = true;
        }
    }
    for (int x = AS_LOOKBACK_WORDS - 1; x > 0; x--) _asPrev[x] = _asPrev[x - 1];
    _asPrev[0] = w;
    if (_asPrevCount < AS_LOOKBACK_WORDS) _asPrevCount++;
}

/** Vietnamese mode, at a word break: are the raw keys an English word the user clearly meant? */
static bool asFewCapitals(const Uint32* keys, const int& count);
static bool _asApostrophe = false;   //the word ends at an apostrophe: allow contraction stems

static int asStatesWithDrops(Uint32* full, const int& maxN) {
    //newest drop first: an older drop's position never counts a newer dropped key
    int n = _stateIndex;
    if (n > maxN) n = maxN;
    memcpy(full, KeyStates, n * sizeof(Uint32));
    for (int d = _asDropN - 1; d >= 0; d--) {
        int p = _asDropPos[d];
        if (p < 0 || p > n || n + 1 > maxN) continue;
        memmove(full + p + 1, full + p, (n - p) * sizeof(Uint32));
        full[p] = _asDropKey[d]; n++;
    }
    return n;
}

static bool asShouldRestoreToEnglishCore() {
    if (!asEnabled() || !_asWordStartOk) return false;
    asInitLetters();
    if (_stateIndex < 2 || _stateIndex < _index) return false;
    char word[AS_KEY_LEN], raw[AS_KEY_LEN];
    bool transformed = false;
    bool wordOk = asWordKey(word, transformed);
    //Telex dropped a key on the way ("seemed" -> "semed", "cheese" -> "chees"): with it back, an English word?
    if (_asDropN > 0 && _stateIndex >= 3 && _stateIndex + _asDropN < MAX_BUFF - 1) {   //4+ keys: "aaa" stays Telex "aa"
        Uint32 full[MAX_BUFF];
        int n = asStatesWithDrops(full, MAX_BUFF);
            bool savedTemp = tempDisableKey;
        checkSpelling(true);
        bool invalid = tempDisableKey;   //the shown word is no syllable ("chée")
        tempDisableKey = savedTemp;
        if (asRawWord(full, n, raw) && asEnglishScore(raw) != AS_MISSING && (!wordOk || !transformed || invalid || asVietnameseScore(word) == AS_MISSING)) {
            memcpy(KeyStates, full, n * sizeof(Uint32));   //restore puts these keys back
            _stateIndex = n;
            _asDropN = 0;
            return true;
        }
    }
    if (!wordOk) return false;
    if (!transformed) {
        //no marks left, but Telex ate a key on the way ("seemed" -> "semed", "cheese" -> "chees"): put back an English word
        if (asRawWord(KeyStates, _stateIndex, raw) && strcmp(raw, word) != 0 && asEnglishScore(raw) != AS_MISSING)
            return true;
#ifndef AS_PLAIN_AFTER_AMBIGUOUS
#define AS_PLAIN_AFTER_AMBIGUOUS 1
#endif
#if AS_PLAIN_AFTER_AMBIGUOUS
        //An English-only word that looks the same in both modes ("makes") right after an ambiguous word that
        //stayed Vietnamese ("thí" = this): together they are English. Switch now and fix the earlier word.
        if (_asPrevCount < 1 || !_asPrev[0].lookbackOk || _asPrev[0].same) return false;
        if (_asPrev[0].en < _asPrev[0].vn + AS_PLAIN_MARGIN) return false;   //the earlier word must lean English
        if (!asRawWord(KeyStates, _stateIndex, raw)) return false;
        return asEnglishScore(raw) != AS_MISSING && asVietnameseScore(raw) == AS_MISSING;
#else
        return false;
#endif
    }
    if (!asRawWord(KeyStates, _stateIndex, raw)) return false;
    int en = asEnglishScore(raw);
    int vn = asVietnameseScore(word);

#ifndef AS_ACRONYM
#define AS_ACRONYM 1
#endif
#ifndef AS_ACRONYM_VN
#define AS_ACRONYM_VN 5     //below ~3 per million: tuned on Tinhte (acronyms) vs all-caps Vietnamese news
#endif
#ifndef AS_ACRONYM_VN_AMID
#define AS_ACRONYM_VN_AMID 15   //right after a lowercase word ("con NAS này"): Caps Lock Vietnamese comes in runs
#endif
#if AS_ACRONYM
    //2+ capitals (NAS, HDD, SATA, GoPro) that Telex turned into a rare or invalid syllable: an acronym or a name
    //not inside a run of capitals: right after a lowercase word ("con NAS này")
    bool afterLower = _asPrevCount >= 1 && _asPrev[0].rawCount >= 1;
    if (afterLower) { for (int x = 0; x < _asPrev[0].rawCount; x++) if (_asPrev[0].raw[x] & CAPS_MASK) afterLower = false; }
    bool vnWordProtected = vn != AS_MISSING && (_isCapsLock || (en == AS_MISSING && _index >= 4));
    if (!vnWordProtected && !asFewCapitals(KeyStates, _stateIndex) && (vn == AS_MISSING || vn < (afterLower ? AS_ACRONYM_VN_AMID : AS_ACRONYM_VN))) {
        bool vowelChanged = false;   //Vietnamese acronyms only have đ changed (VĐV, HĐND, BĐS): they stay
        bool vowelModified = false;  //circumflex/horn/breve (â ê ô ă ơ ư) in a valid non-English syllable (BẤM, BẮP, ĐÊY)
        for (int x = 0; x < _index; x++) {
            char c = asLetterOf(TypingWord[x]);
            if (c == 'a' || c == 'e' || c == 'i' || c == 'o' || c == 'u' || c == 'y') {
                if (TypingWord[x] & (MARK_MASK | TONE_MASK | TONEW_MASK)) vowelChanged = true;
                if (TypingWord[x] & (TONE_MASK | TONEW_MASK)) vowelModified = true;
            }
        }
        if (vowelChanged && !(vn != AS_MISSING && en == AS_MISSING && vowelModified)) return true;
    }
#endif
    if (en == AS_MISSING && _asApostrophe) {             //a contraction stem: doesn't, isn't, wasn't -> is it "does" + n?
        size_t n = strlen(raw);
        if (n >= 3 && raw[n - 1] == 'n') { raw[n - 1] = 0; en = asEnglishScore(raw); raw[n - 1] = 'n'; }
    }
#ifndef AS_RESTORE_UNKNOWN
#define AS_RESTORE_UNKNOWN 3   //min letters for restoring a word that is neither Vietnamese nor in the English list
#endif
#if AS_RESTORE_UNKNOWN > 0
    //not a Vietnamese syllable and not a known English word either: a foreign word (TestFlight, analytics)
    if (en == AS_MISSING) {
        if (vn != AS_MISSING || _stateIndex < AS_RESTORE_UNKNOWN) return false;
#ifndef AS_UNKNOWN_ALLOW_MODIFIERS
        //Vietnamese-only modifiers (â ê ô ă ơ ư đ) mean the user was writing Vietnamese: a typo, not a foreign
        //word. Unless the keys have several vowel groups: no single syllable has that (analytics -> "ânlytics").
        int vowelGroups = 0;
        bool inVowel = false;
        for (int x = 0; x < _stateIndex; x++) {
            char c = asLetterOf(KeyStates[x]);
            bool v = c == 'a' || c == 'e' || c == 'i' || c == 'o' || c == 'u' || c == 'y';
            if (v && !inVowel) vowelGroups++;
            inVowel = v;
        }
        if (vowelGroups <= 1)
            for (int x = 0; x < _index; x++) if (TypingWord[x] & (TONE_MASK | TONEW_MASK)) return false;
#endif
        //rare but valid syllables (riệt, chịt) are not in the list: require the spelling rules to fail too
        bool savedTemp = tempDisableKey;
        checkSpelling(true);
        bool invalid = tempDisableKey;
        tempDisableKey = savedTemp;
        return invalid;
    }
#else
    if (en == AS_MISSING) return false;
#endif
#ifndef AS_VN_EXTREME
#define AS_VN_EXTREME 99    //an English word this many points more common wins even over a common Vietnamese word
#endif
#ifndef AS_TIE_PREV
#define AS_TIE_PREV 5       //a tie leaning English (3x) goes English right after a clearly English word
#endif
    //word pairs: the reading that follows the previous word more often in real text
    if (_asBigramWeight > 0 && en != AS_MISSING && vn != AS_MISSING && _asPrevCount >= 1) {
        char praw[AS_KEY_LEN];
        if (asRawWord(_asPrev[0].raw, _asPrev[0].rawCount, praw)) {
            int vote = asBigramVote(praw, !_asPrev[0].same, raw);
            if (vote != 0) return en - vn - vote >= AS_PREFER && (vn < AS_VN_FLOOR || vote <= -AS_PREFER);
        }
    }
    if (en != AS_MISSING && vn != AS_MISSING && en - vn >= AS_TIE_PREV && _asPrevCount >= 1 &&
        _asPrev[0].same && _asPrev[0].en != AS_MISSING && _asPrev[0].vn == AS_MISSING)
        return true;   //"video call thí" -> "this"
    return vn == AS_MISSING || (vn < AS_VN_FLOOR && en - vn >= AS_PREFER) || en - vn >= AS_VN_EXTREME;
}

/** Whether to put the word back to the keys typed. A foreign word restored as typed gets back the keys
 *  Telex undid on the way too ("succeed", not "succed"); a known English word without them stays. */
static bool asShouldRestoreToEnglish() {
    if (!asShouldRestoreToEnglishCore()) return false;
    if (_asDropN > 0 && _stateIndex >= 3 && _stateIndex + _asDropN < MAX_BUFF - 1) {
        char raw[AS_KEY_LEN];
        Uint32 full[MAX_BUFF];
        int n = asStatesWithDrops(full, MAX_BUFF - 1);
        //only for words of 2+ vowel groups (succeed): in one syllable "ooo" is the Telex undo ("cuooocf" -> "cuoocf")
        int groups = 0; bool inV = false;
        for (int x = 0; x < n; x++) { char c = asLetterOf(full[x]); bool v = c == 'a' || c == 'e' || c == 'i' || c == 'o' || c == 'u' || c == 'y'; if (v && !inV) groups++; inV = v; }
        if (groups >= 2 && !(asRawWord(KeyStates, _stateIndex, raw) && asEnglishScore(raw) != AS_MISSING)) {
            memcpy(KeyStates, full, n * sizeof(Uint32));
            _stateIndex = n;
            _asDropN = 0;
        }
    }
    return true;
}

/** Before a hyphen: a rare w-word ("ưi") starts an English compound ("Wi-Fi"). */
static bool asHyphenRestore() {
    if (!asEnabled() || !_asWordStartOk || _stateIndex < 2 || _stateIndex < _index) return false;
    asInitLetters();
    char word[AS_KEY_LEN];
    bool transformed = false;
    bool ok = asWordKey(word, transformed);
    if (!ok || !transformed) return false;
    //only words starting with w (Telex "ư"): "nơ-ron", "rơ-moóc", "táp-lô" are Vietnamese loanwords
    if (asLetterOf(KeyStates[0]) != 'w') return false;
    int vn = asVietnameseScore(word);
    return vn == AS_MISSING || vn < AS_VN_FLOOR;
}

/** Puts the raw keys back (like "restore if wrong spelling") and asks for English.
 *  Ambiguous words just before it (look-back) are put back to their keys too. */
static void asRestoreToEnglish(const int& handleCode) {
    //how many earlier words follow the switch: consecutive, ambiguous, and fitting in the output buffer.
    //Not after an acronym (2+ capitals): Vietnamese text is full of them, so they say nothing about the
    //words before ("bên ASL", "của USA" stay Vietnamese)
    int back = 0, newCount = _stateIndex, deleteCount = _index;
    bool acronym = !asFewCapitals(KeyStates, _stateIndex);
    while (!acronym && back < _asPrevCount && _asPrev[back].lookbackOk &&
           newCount + _asPrev[back].rawCount + 1 < MAX_BUFF && deleteCount + _asPrev[back].shownCount + 1 < MAX_BUFF) {
        newCount += _asPrev[back].rawCount + 1;
        deleteCount += _asPrev[back].shownCount + 1;
        back++;
    }
    while (back > 0 && _asPrev[back - 1].same) {         //no need to retype unchanged words at the far end
        back--;
        newCount -= _asPrev[back].rawCount + 1;
        deleteCount -= _asPrev[back].shownCount + 1;
    }
    Uint32 out[MAX_BUFF];
    int n = 0;
    vAutoSwitchUndoCount = 0;
    for (int b = back - 1; b >= 0; b--) {
        for (int x = 0; x < _asPrev[b].rawCount; x++) out[n++] = _asPrev[b].raw[x];
        out[n++] = KEY_SPACE;
        for (int x = 0; x < _asPrev[b].shownCount; x++) vAutoSwitchUndoData[vAutoSwitchUndoCount++] = _asPrev[b].shown[x];
        vAutoSwitchUndoData[vAutoSwitchUndoCount++] = KEY_SPACE;
    }
    for (int x = 0; x < _index && vAutoSwitchUndoCount < MAX_BUFF; x++) {
        vAutoSwitchUndoData[vAutoSwitchUndoCount++] = GET(TypingWord[x]);
    }
    for (i = 0; i < _stateIndex; i++) {
        TypingWord[i] = KeyStates[i];
        out[n++] = KeyStates[i];
    }
    hCode = handleCode;
    hBPC = deleteCount;
    hNCC = n;
    for (int x = 0; x < n; x++) hData[n - 1 - x] = out[x];
    _index = _stateIndex;
    _asPrevCount = 0;
    vAutoSwitchRequest = 0;
}

/** Break keys that end a word for auto switch (not arrows, tab, esc, mouse or shortcuts). */
static bool asIsSwitchBreak(const vKeyEvent& event, const Uint16& data, const Uint8& capsStatus, const bool& otherControlKey) {
    if (event != vKeyEvent::Keyboard || otherControlKey) return false;
    return data == KEY_COMMA || data == KEY_DOT || data == KEY_SEMICOLON || data == KEY_ENTER || data == KEY_RETURN ||
           data == KEY_QUOTE ||                                 //closing quote, or an apostrophe: doesn't, we're
           (data == KEY_SLASH && capsStatus == 1) || (data == KEY_1 && capsStatus == 1) || (data == KEY_0 && capsStatus == 1) ||
           (data == KEY_9 && capsStatus == 1) ||                //"(" right after a word: web(làm
           data == KEY_LEFT_BRACKET || data == KEY_RIGHT_BRACKET;
}

/** Everything the engine keeps between keys, so a word can be replayed on a scratch session. */
struct AsEngineState {
    Uint32 word[MAX_BUFF], states[MAX_BUFF];
    Byte index, stateIndex;
    bool tempDisable, useSpellingBefore, wordStartOk, statesLost, isCapsLock;
    int dropN; int dropPos[AS_MAX_DROPS]; Uint32 dropKey[AS_MAX_DROPS];
    int spaceCount, checkSpelling, language;
    int autoSwitchRequest, doubleCount, doubleFirst;
    bool doubleWordStartOk, doubleCapsLock;
    Uint32 doubleKeys[MAX_BUFF];
    vector<Uint32> longWord, special, statesData;
    list<vector<Uint32>> typing;
    vKeyHookState hook;
};

static void asSaveState(AsEngineState& st) {
    memcpy(st.word, TypingWord, sizeof(TypingWord));
    memcpy(st.states, KeyStates, sizeof(KeyStates));
    st.index = _index; st.stateIndex = _stateIndex; st.statesLost = _statesLost; st.isCapsLock = _isCapsLock;
    st.tempDisable = tempDisableKey; st.useSpellingBefore = _useSpellCheckingBefore;
    st.wordStartOk = _asWordStartOk;
    st.dropN = _asDropN; memcpy(st.dropPos, _asDropPos, sizeof(_asDropPos)); memcpy(st.dropKey, _asDropKey, sizeof(_asDropKey));
    st.spaceCount = _spaceCount; st.checkSpelling = vCheckSpelling;
    st.language = vLanguage;
    st.autoSwitchRequest = vAutoSwitchRequest;
    st.doubleCount = _asDoubleCount;
    st.doubleFirst = _asDoubleFirst;
    st.doubleWordStartOk = _asDoubleWordStartOk;
    st.doubleCapsLock = _asDoubleCapsLock;
    memcpy(st.doubleKeys, _asDoubleKeys, sizeof(_asDoubleKeys));
    st.longWord.swap(_longWordHelper);
    st.special.swap(_specialChar);
    st.statesData.swap(_typingStatesData);
    st.typing.swap(_typingStates);
    st.hook = std::move(HookState);
}

static void asRestoreState(AsEngineState& st) {
    memcpy(TypingWord, st.word, sizeof(TypingWord));
    memcpy(KeyStates, st.states, sizeof(KeyStates));
    _index = st.index; _stateIndex = st.stateIndex; _statesLost = st.statesLost; _isCapsLock = st.isCapsLock;
    tempDisableKey = st.tempDisable; _useSpellCheckingBefore = st.useSpellingBefore;
    _asWordStartOk = st.wordStartOk;
    _asDropN = st.dropN; memcpy(_asDropPos, st.dropPos, sizeof(_asDropPos)); memcpy(_asDropKey, st.dropKey, sizeof(_asDropKey));
    _spaceCount = st.spaceCount; vCheckSpelling = st.checkSpelling;
    vLanguage = st.language;
    vAutoSwitchRequest = st.autoSwitchRequest;
    _asDoubleCount = st.doubleCount;
    _asDoubleFirst = st.doubleFirst;
    _asDoubleWordStartOk = st.doubleWordStartOk;
    _asDoubleCapsLock = st.doubleCapsLock;
    memcpy(_asDoubleKeys, st.doubleKeys, sizeof(_asDoubleKeys));
    _longWordHelper.swap(st.longWord);
    _specialChar.swap(st.special);
    _typingStatesData.swap(st.statesData);
    _typingStates.swap(st.typing);
    HookState = std::move(st.hook);
}

struct AsReplayCacheEntry {
    Uint32 keys[MAX_BUFF];
    int count;
    int vn;
    Uint32 result[MAX_BUFF];
    int resultCount;
    bool changed;
    Uint32 states[MAX_BUFF];
    int statesCount;
    Uint32 settings;
    bool valid;
};
static AsReplayCacheEntry s_replayCache[4] = {};
static unsigned int s_replayCacheHead = 0;

static void asResetReplayCache() {
    for (int i = 0; i < 4; i++) {
        s_replayCache[i].valid = false;
    }
}

void vResetReplayCache() {
    asResetReplayCache();
}

static const unordered_map<Uint16, Uint32>& utf16ToWordElemMap() {
    static unordered_map<Uint16, Uint32>* s_map = nullptr;
    if (s_map) return *s_map;

    auto* m = new unordered_map<Uint16, Uint32>();
    for (int ch = 'a'; ch <= 'z'; ch++) {
        auto it = _characterMap.find((Uint32)ch);
        if (it != _characterMap.end()) (*m)[(Uint16)ch] = it->second & (CHAR_MASK | CAPS_MASK);
    }
    for (int ch = 'A'; ch <= 'Z'; ch++) {
        auto it = _characterMap.find((Uint32)ch);
        if (it != _characterMap.end()) (*m)[(Uint16)ch] = it->second & (CHAR_MASK | CAPS_MASK);
    }
    for (int ch = '0'; ch <= '9'; ch++) {
        auto it = _characterMap.find((Uint32)ch);
        if (it != _characterMap.end()) (*m)[(Uint16)ch] = it->second & (CHAR_MASK | CAPS_MASK);
    }

    static const Uint16 baseKeys[] = {KEY_A, KEY_E, KEY_I, KEY_O, KEY_U, KEY_Y, KEY_D};
    static const Uint32 tones[] = {0, TONE_MASK, TONEW_MASK};
    static const Uint32 marks[] = {0, MARK1_MASK, MARK2_MASK, MARK3_MASK, MARK4_MASK, MARK5_MASK};
    for (Uint16 base : baseKeys) {
        for (Uint32 caps : {0u, (Uint32)CAPS_MASK}) {
            for (Uint32 tone : tones) {
                for (Uint32 mark : marks) {
                    if (base == KEY_D && (tone != TONE_MASK || mark != 0)) continue;
                    if ((base == KEY_I || base == KEY_Y) && tone != 0) continue;
                    if (base == KEY_E && tone == TONEW_MASK) continue;
                    if (base == KEY_U && tone == TONE_MASK) continue;
                    if (tone == 0 && mark == 0) continue;
                    Uint32 elem = (Uint32)base | caps | tone | mark;
                    Uint32 gc = getCharacterCode(elem);
                    Uint16 u = (Uint16)(gc & 0xFFFF);
                    if ((gc & CHAR_CODE_MASK) && u != 0) {
                        (*m)[u] = elem;
                    }
                }
            }
        }
    }
    s_map = m;
    return *s_map;
}

bool vKeySyncCurrentWordFromUTF16(const Uint16* chars, int count, bool capsLock, bool wordStartOk) {
    startNewSession();
    _asPrevCount = 0;
    _asWordStartOk = wordStartOk;
    if (!chars || count <= 0) {
        return true;
    }
    if (count >= MAX_BUFF) {
        _asWordStartOk = false;
        return false;
    }
    const auto& map = utf16ToWordElemMap();
    Uint32 rebuilt[MAX_BUFF];
    for (int idx = 0; idx < count; idx++) {
        auto it = map.find(chars[idx]);
        if (it == map.end()) {
            startNewSession();
            _asWordStartOk = false;
            return false;
        }
        rebuilt[idx] = it->second;
    }
    for (int idx = 0; idx < count; idx++) {
        TypingWord[idx] = rebuilt[idx];
    }
    _index = (Byte)count;
    _isCapsLock = capsLock;
    _statesLost = !asResyncStates(capsLock);
    if (vCheckSpelling) {
        checkSpelling();
    }
    return true;
}

static inline Uint32 asCurrentSettings() {
    return (vUseModernOrthography & 1) | ((vCheckSpelling & 1) << 1) | ((vRestoreIfWrongSpelling & 1) << 2) | ((vTeencode & 1) << 3);
}

/** Replays raw keys through the Telex engine on a scratch session. Returns the Vietnamese score of
 *  the result (AS_MISSING if it isn't a real syllable or nothing changed) and the result characters. */
static int asReplay(const Uint32* keys, const int& count, Uint32* result, int& resultCount, bool* changed = NULL, Uint32* states = NULL) {
    Uint32 currentSettings = asCurrentSettings();
    if (count > 0 && count < MAX_BUFF) {
        for (int i = 0; i < 4; i++) {
            if (s_replayCache[i].valid && s_replayCache[i].settings == currentSettings && s_replayCache[i].count == count && memcmp(s_replayCache[i].keys, keys, count * sizeof(Uint32)) == 0) {
                resultCount = s_replayCache[i].resultCount;
                memcpy(result, s_replayCache[i].result, resultCount * sizeof(Uint32));
                if (changed) *changed = s_replayCache[i].changed;
                if (states) memcpy(states, s_replayCache[i].states, s_replayCache[i].statesCount * sizeof(Uint32));
                return s_replayCache[i].vn;
            }
        }
    }
    resultCount = 0;
    AsEngineState saved;
    asSaveState(saved);
    _spaceCount = 0;
    resetSessionKeepNav();
    for (int x = 0; x < count; x++) {
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, (Uint16)(keys[x] & CHAR_MASK), (keys[x] & CAPS_MASK) ? 1 : 0, false);
    }
    int vn = AS_MISSING;
    char word[AS_KEY_LEN];
    bool transformed = false;
    bool keyOk = asWordKey(word, transformed);
    bool replayChanged = keyOk ? transformed : true;
    if (changed) *changed = replayChanged;
    Uint32 localStates[MAX_BUFF];
    int localStatesCount = 0;
    if (keyOk && transformed) {
        vn = asVietnameseScore(word);
        if (vn != AS_MISSING) {
            for (int x = 0; x < _index && x < MAX_BUFF; x++) {
                localStates[x] = TypingWord[x];
                if (states) states[x] = TypingWord[x];
                result[resultCount++] = GET(TypingWord[x]);
            }
            localStatesCount = _index < MAX_BUFF ? _index : MAX_BUFF;
        }
    }
    asRestoreState(saved);
    if (count > 0 && count < MAX_BUFF) {
        unsigned int idx = (s_replayCacheHead++) & 3u;
        memcpy(s_replayCache[idx].keys, keys, count * sizeof(Uint32));
        s_replayCache[idx].count = count;
        s_replayCache[idx].vn = vn;
        s_replayCache[idx].resultCount = resultCount;
        memcpy(s_replayCache[idx].result, result, resultCount * sizeof(Uint32));
        s_replayCache[idx].changed = replayChanged;
        memcpy(s_replayCache[idx].states, localStates, localStatesCount * sizeof(Uint32));
        s_replayCache[idx].statesCount = localStatesCount;
        s_replayCache[idx].settings = currentSettings;
        s_replayCache[idx].valid = true;
    }
    return vn;
}

static bool asFewCapitals(const Uint32* keys, const int& count) {
    int capitals = 0;
    for (int x = 0; x < count; x++) {
        if (!(keys[x] & CAPS_MASK)) continue;
        //DD is one letter, Đ: "DDaf Nawngx" is Đà Nẵng, while DDR, DDoS still have two capitals
        if (x > 0 && (keys[x] & CHAR_MASK) == KEY_D && (keys[x - 1] & CHAR_MASK) == KEY_D && (keys[x - 1] & CAPS_MASK)) continue;
        capitals++;
    }
    return capitals < 2;   //USA, EST, IRS, camelCase: acronyms and identifiers stay as typed
}

/*==========================================================================================================*/


/** ← then → back to the same spot inside a word: the word is still the one being typed. The engine keeps its
 *  state from before the first ← and puts it back when the cursor returns, instead of starting a new word there
 *  ("th ← → if" gave "thif"). Only plain arrows within the word count; anything else forgets it. */
static AsEngineState* _navSaved = NULL;
static int _navOffset = 0;      //how far left of the word's end the cursor is (≤ 0)
static int _navPrevCount = 0;  //the look-back words (they're before the word's end, not before the cursor while away)
static void navForget() {
    if (_navSaved) {
        delete _navSaved;
        _navSaved = NULL;
    }
    _navOffset = 0;
}

static void resetEngineState() {
    navForget();
    memset(TypingWord, 0, sizeof(TypingWord));
    _index = 0;
    memset(KeyStates, 0, sizeof(KeyStates));
    _stateIndex = 0;
    _statesLost = false;
    _longWordHelper.clear();
    _specialChar.clear();
    _typingStatesData.clear();
    _typingStates.clear();
    _spaceCount = 0;
    tempDisableKey = false;

    _asDropN = 0;
    _asDoubleCount = 0;
    _asDoubleFirst = -1;
    _asDoubleWordStartOk = true;
    _asDoubleCapsLock = false;
    _asPrevCount = 0;
    _asWordStartOk = true;
    vAutoSwitchUndoCount = 0;
    vAutoSwitchRequest = -1;

    memset(&HookState, 0, sizeof(HookState));
    HookState.code = vDoNothing;

    asResetReplayCache();
    memset(s_bigramCache, 0, sizeof(s_bigramCache));
    s_bigramCacheHead = 0;
}

void vKeyHandleEvent(const vKeyEvent& event,
                     const vKeyEventState& state,
                     const Uint16& data,
                     const Uint8& capsStatus,
                     const bool& otherControlKey) {
    if (event == vKeyEvent::Keyboard && (data == KEY_LEFT || data == KEY_RIGHT) && capsStatus != 1 && !otherControlKey) {
        if (data == KEY_LEFT && _navOffset == 0 && (_index > 0 || _spaceCount > 0)) {   //in a word, or right after one
            navForget(); _navSaved = new AsEngineState(); asSaveState(*_navSaved);
            _navPrevCount = _asPrevCount; _asPrevCount = 0;   //away from the word, look-back must not reach the old words
            //asSaveState moved the history out: the word is gone from the live state until the cursor comes back
            _navOffset = -1;
            resetSessionKeepNav();
            hCode = vDoNothing; hBPC = 0; hNCC = 0; hExt = 1;
            return;
        }
        if (_navSaved && data == KEY_LEFT) { _navOffset--; hCode = vDoNothing; hBPC = 0; hNCC = 0; hExt = 1; return; }
        if (_navSaved && data == KEY_RIGHT) {
            if (++_navOffset == 0) { asRestoreState(*_navSaved); delete _navSaved; _navSaved = NULL; _asPrevCount = _navPrevCount; }   //back at the word's end
            hCode = vDoNothing; hBPC = 0; hNCC = 0; hExt = 1;
            return;
        }
    }
    if (_navSaved) navForget();
    _isCaps = (capsStatus == 1 || //shift
               capsStatus == 2); //caps lock
    if ((IS_NUMBER_KEY(data) && capsStatus == 1)
        || otherControlKey || isWordBreak(event, state, data) || (IS_NUMBER_KEY(data) && (_index == 0 || _spaceCount > 0))) {   //a digit after a space starts a new word: "mua 1casi" -> "1cái"; glued to letters (abc1def) it stays part of them
        hCode = vDoNothing;
        hBPC = 0;
        hNCC = 0;
        hExt = 1; //word break
        
        _asApostrophe = data == KEY_QUOTE && capsStatus != 1;
        //after a space the word was already checked at the space: a later ( . , etc. must not reach back over the space
        //("zẻo" space "(" gave "zzero("; same for hyphen)
        bool asSwitch = (asIsSwitchBreak(event, data, capsStatus, otherControlKey) && _spaceCount == 0 && asShouldRestoreToEnglish()) ||
                        (data == KEY_MINUS && capsStatus != 1 && !otherControlKey && _spaceCount == 0 && asHyphenRestore());   //a hyphen after a space isn't part of the word ("wr -" gave "wr wr-")
        _asApostrophe = false;
        if (asSwitch) {
            asRestoreToEnglish(vRestoreAndStartNewSession); //auto switch: an English word typed in Vietnamese mode
        } else if (vRestoreIfWrongSpelling && isWordBreak(event, state, data)) { //restore key if wrong spelling with break-key
            if (!tempDisableKey && vCheckSpelling) {
                checkSpelling(true); //force check spelling
            }
            if (tempDisableKey && !checkRestoreIfWrongSpelling(vRestoreAndStartNewSession)) {
                hCode = vDoNothing;
            }
        }
        
        _isCharKeyCode = state == KeyDown && std::find(_charKeyCode.begin(), _charKeyCode.end(), data) != _charKeyCode.end();
        if (!_isCharKeyCode) { //clear all line cache
            _specialChar.clear();
            _typingStates.clear();
        } else { //check and save current word
            if (_spaceCount > 0) {
                saveWord(KEY_SPACE, _spaceCount);
                _spaceCount = 0;
            } else {
                saveWord();
            }
            if (_specialChar.size() >= MAX_OVERFLOW_CHARS) {
                _specialChar.erase(_specialChar.begin());
            }
            _specialChar.push_back(data | ((capsStatus == 1) ? CAPS_MASK : 0));
            hExt = 3;//normal word
        }
        
        if (hCode == vDoNothing || event == vKeyEvent::Mouse) {   //a click: the apps drop the restore, so nothing calls startNewSession for it
            startNewSession();
            vCheckSpelling = _useSpellCheckingBefore;
        }
        _asPrevCount = 0;
        //the next word is a whole word only after whitespace, a click, a shortcut or an opening ( [ { " ',
        //not after . _ - / etc.
        _asWordStartOk = event == vKeyEvent::Mouse || otherControlKey || data == KEY_ENTER || data == KEY_RETURN || data == KEY_TAB ||
                         (data == KEY_9 && capsStatus == 1) || data == KEY_LEFT_BRACKET || data == KEY_QUOTE;
    } else if (data == KEY_SPACE) {
        if (!tempDisableKey && vCheckSpelling) {
            checkSpelling(true); //force check spelling
        }
        if (asShouldRestoreToEnglish()) { //auto switch: an English word typed in Vietnamese mode
            asRestoreToEnglish(vRestore);
            _spaceCount++;
        } else if (vRestoreIfWrongSpelling && tempDisableKey) { //restore key if wrong spelling
            if (!checkRestoreIfWrongSpelling(vRestore)) {
                hCode = vDoNothing;
            }
            _spaceCount++;
        } else { //do nothing with SPACE KEY
            hCode = vDoNothing;
            _spaceCount++;
        }
        //look-back memory: only words separated by a single space count. A word put back as typed ("tooib") isn't
        //remembered, so it ends the history: else look-back takes the word before it as adjacent ("thí tothis makes")
        if ((hCode == vDoNothing || vAutoSwitchRequest == 0) && _spaceCount == 1) asRememberWord(); else _asPrevCount = 0;
        //save word
        if (_spaceCount == 1) {
            if (_specialChar.size() > 0) {
                saveSpecialChar();
            } else {
                saveWord();
            }
        }
        vCheckSpelling = _useSpellCheckingBefore;
        _asWordStartOk = true;
    } else if (data == KEY_DELETE) {
        _asPrevCount = 0;
        hCode = vDoNothing;
        hExt = 2; //delete
        if (_specialChar.size() > 0) {
            _specialChar.pop_back();
            if (_specialChar.size() == 0) {
                restoreLastTypingState(capsStatus == 2);
            }
        } else if (_spaceCount > 0) { //previous char is space
            _spaceCount--;
            if (_spaceCount == 0) { //restore word
                restoreLastTypingState(capsStatus == 2);
            }
        } else {
            bool hadPoppedKey = (_stateIndex > 0);
            Uint32 poppedKey = hadPoppedKey ? KeyStates[_stateIndex - 1] : 0;
            if (_stateIndex > 0) {
                _stateIndex--;
                while (_asDropN > 0 && _stateIndex < _asDropPos[_asDropN - 1]) _asDropN--;
            }
            if (_index > 0){
                _index--;
                Uint32 deletedElem = TypingWord[_index];
                bool several = (deletedElem & (TONE_MASK | TONEW_MASK | MARK_MASK | CHAR_CODE_MASK)) != 0;
                bool keyMismatch = !hadPoppedKey || ((poppedKey & CHAR_MASK) != (deletedElem & CHAR_MASK));
                if ((several || keyMismatch) && _longWordHelper.empty()) {
                    _statesLost = !asResyncStates(capsStatus == 2);
                }
                if (_longWordHelper.size() > 0) {
                    //right shift
                    for (i = MAX_BUFF - 1; i > 0; i--) {
                        TypingWord[i] = TypingWord[i-1];
                    }
                    TypingWord[0] = _longWordHelper.back();
                    _longWordHelper.pop_back();
                    _index++;
                }
                if (vCheckSpelling)
                    checkSpelling();
                else
                    tempDisableKey = false;
            }
            hBPC = 0;
            hNCC = 0;
            hExt = 2; //delete key
            if (_index == 0) {
                startNewSession();
                _specialChar.clear();
                restoreLastTypingState(capsStatus == 2);
            } else { //August 23rd continue check grammar
                checkGrammar(1);
            }
        }
        if (_index == 0) {
            if (_specialChar.empty()) {
                if (_spaceCount > 0 || _typingStates.empty()) {
                    _asWordStartOk = true;
                }
            } else {
                Uint32 tail = _specialChar.back();
                _asWordStartOk = (tail == (KEY_9 | CAPS_MASK) ||
                                  (tail & CHAR_MASK) == KEY_LEFT_BRACKET ||
                                  (tail & CHAR_MASK) == KEY_QUOTE);
            }
        }
    } else { //START AND CHECK KEY
        if (_spaceCount > 0) {
            hBPC = 0;
            hNCC = 0;
            hExt = 0;
            startNewSession();
            //continute save space
            saveWord(KEY_SPACE, _spaceCount);
            _spaceCount = 0;
        } else if (_specialChar.size() > 0) {
            saveSpecialChar();
        }

        if (capsStatus != 2) _isCapsLock = false;
        bool keyCaps = IS_NUMBER_KEY(data) ? (capsStatus == 1) : _isCaps;
        insertState(data, keyCaps); //save state
        
        if (!IS_SPECIALKEY(data) || tempDisableKey) { //do nothing
            hCode = vDoNothing;
            hBPC = 0;
            hNCC = 0;
            hExt = 3; //normal key
            insertKey(data, keyCaps);
        } else { //check and update key
            //restore state
            hCode = vDoNothing;
            hExt = 3; //normal key
            handleMainKey(data, keyCaps);
            //auto switch: the same tone key pressed twice undoes the tone, a strong sign of English
            if (hCode == vRestore && asEnabled() && IS_MARK_KEY(data)) {
                vAutoSwitchRequest = 0;
                //Switching to English: put the whole word back to the keys typed, not just the undone tone
                //("tomor", not "tômr"). The second press is added after these by the caller (vRestore).
                //Keep only the single pressed consonant while typing so Telex tone-undo ("ar", "or",
                //"bar") never spuriously doubles mid-word; the end of the word decides whether the double
                //letter was meant (vAutoSwitchFixDoubledKey).
                if (_stateIndex >= 2 && wordFitsBuffer()) {   //a longer word gets the plain Telex undo
                    int first = -1;                                  //the press that set the tone
                    for (int x = _stateIndex - 2; x >= 0; x--)
                        if ((KeyStates[x] & CHAR_MASK) == data) { first = x; break; }
                    hBPC = _index;
                    hNCC = 0;
                    for (int x = _stateIndex - 2; x >= 0; x--)
                        if (x != first) hData[hNCC++] = KeyStates[x];
                    //remember the word for the end-of-word decision
                    _asDoubleCount = _stateIndex;
                    _asDoubleFirst = first;
                    _asDoubleWordStartOk = _asWordStartOk;
                    _asDoubleCapsLock = _isCapsLock;
                    memcpy(_asDoubleKeys, KeyStates, _stateIndex * sizeof(Uint32));
                }
            }
        }

        if (!IS_KEY_D(data)) {
            if (hCode == vDoNothing) {
                checkGrammar(-1);
            } else if (hCode != vRestore) {
                checkGrammar(0);
            }
        }
        
        if (hCode == vRestore) {
            insertKey(data, keyCaps);
            if (_stateIndex > 0 && vAutoSwitchRequest != 0) {
                if (_asDropN == AS_MAX_DROPS) { memmove(_asDropPos, _asDropPos + 1, sizeof(int) * (AS_MAX_DROPS - 1)); memmove(_asDropKey, _asDropKey + 1, sizeof(Uint32) * (AS_MAX_DROPS - 1)); _asDropN--; }
                _asDropPos[_asDropN] = _stateIndex - 1; _asDropKey[_asDropN] = KeyStates[_stateIndex - 1]; _asDropN++;
            }
            _stateIndex--;
        }
    }
    
    //Debug
    //cout<<"index "<<(int)_index<< ", stateIndex "<<(int)_stateIndex<<", word "<<_typingStates.size()<<", long word "<<_longWordHelper.size()<< endl;
    //cout<<"backspace "<<(int)hBPC<<endl;
    //cout<<"new char "<<(int)hNCC<<endl<<endl;
}

bool vAutoSwitchUndoDoubledKeyOnBackspace() {
    int n = _asDoubleCount;
    int first = _asDoubleFirst;
    bool wordStartOk = _asDoubleWordStartOk;
    bool capsLock = _asDoubleCapsLock;
    _asDoubleCount = 0;
    _asDoubleFirst = -1;
    _asDoubleWordStartOk = true;
    _asDoubleCapsLock = false;
    if (n < 2 || first < 0 || first >= n - 1 || n > MAX_BUFF) {
        startNewSession();
        return false;
    }
    Uint32 prefix[MAX_BUFF];
    int k = 0;
    // _asDoubleKeys[n - 1] is the second mark press (at the end of the m = n - 1 screen chars).
    // After Backspace removes that trailing char, prefix[0..k) are the remaining keys.
    for (int x = 0; x < n - 1; x++) {
        if (x != first) prefix[k++] = _asDoubleKeys[x];
    }
    int screenLen = n - 1;
    startNewSession();
    _asWordStartOk = wordStartOk;
    if (k <= 0) {
        _isCapsLock = capsLock;
        hCode = vDoNothing;
        hBPC = 0;
        hNCC = 0;
        return false;
    }
    for (int x = 0; x < k; x++) {
        vKeyHandleEvent(vKeyEvent::Keyboard,
                        vKeyEventState::KeyDown,
                        (Uint16)(prefix[x] & CHAR_MASK),
                        (prefix[x] & CAPS_MASK) ? 1 : 0,
                        false);
    }
    _isCapsLock = capsLock;
    vAutoSwitchRequest = -1;
    bool transformed = (_index != k);
    for (int x = 0; x < _index && !transformed; x++) {
        if (TypingWord[x] & (TONE_MASK | TONEW_MASK | MARK_MASK | CHAR_CODE_MASK)) {
            transformed = true;
        }
    }
    if (!transformed) {
        hCode = vDoNothing;
        hBPC = 0;
        hNCC = 0;
        return false;
    }
    hCode = vWillProcess;
    hBPC = (Byte)screenLen;
    hNCC = _index;
    hExt = 3;
    for (int x = 0; x < _index; x++) {
        hData[_index - 1 - x] = GET(TypingWord[x]);
    }
    return true;
}

bool vAutoSwitchFixDoubledKey(const Uint32* keys, const int& count) {
    int n = _asDoubleCount;
    _asDoubleCount = 0;
    if (!asEnabled() || n < 2 || _asDoubleFirst < 0 || count < 0 || n + count >= AS_KEY_LEN || n + count >= MAX_BUFF) return false;
    asInitLetters();
    Uint32 full[MAX_BUFF], single[MAX_BUFF];
    memcpy(full, _asDoubleKeys, n * sizeof(Uint32));
    for (int x = 0; x < count; x++) full[n + x] = keys[x];
    int total = n + count, m = 0;
    for (int x = 0; x < total; x++) if (x != _asDoubleFirst) single[m++] = full[x];
    char rawFull[AS_KEY_LEN], rawSingle[AS_KEY_LEN];
    if (!asRawWord(full, total, rawFull) || !asRawWord(single, m, rawSingle)) return false;
    int sFull = asEnglishScore(rawFull), sSingle = asEnglishScore(rawSingle);
    bool enFull = sFull != AS_MISSING, enSingle = sSingle != AS_MISSING;
    //Keep 2-3 letter Telex-undone words single ("ar", "or", "er", "of", "as") so a word break doesn't turn "ar" into "arr".
    if (count == 0 && total <= 3) return false;
    bool upgrade = (enFull && (!enSingle || sFull - sSingle >= AS_PREFER)) ||
                   (!enSingle && !asFewCapitals(full, total));   //"terible" -> "terrible", "les" -> "less", ASUS not "AUS"
    if (!upgrade || m < 1 || total < 1) return false;
    vAutoSwitchUndoCount = 0;   //Backspace right after puts back what was on screen
    for (int x = 0; x < m; x++) vAutoSwitchUndoData[vAutoSwitchUndoCount++] = single[x];
    hCode = vRestore;          //platform sends the new text, then the break key itself
    hBPC = (Byte)m;
    hNCC = (Byte)total;
    hExt = 3;
    for (int x = 0; x < total; x++) hData[total - 1 - x] = full[x];
    return true;
}

static Uint16 asKeyOfLetter(char c) {
    return (c >= 'a' && c <= 'z') ? _letterKeyCodes[c - 'a'] : 0;
}

int vAutoSwitchWordScore(const int& vietnamese, const char* letters, Uint16* rendered, int* renderedLen) {
    int n = (int)strlen(letters);
    if (rendered && renderedLen) *renderedLen = 0;
    if (n == 0 || n >= AS_KEY_LEN - 1) return AS_MISSING;
    asInitLetters();
    if (!vietnamese) {
        int s = asEnglishScore(letters);
        if (s != AS_MISSING && rendered && renderedLen) { for (int i = 0; i < n; i++) rendered[i] = letters[i]; *renderedLen = n; }
        return s;
    }
    Uint32 keys[AS_KEY_LEN], result[MAX_BUFF];
    for (int i = 0; i < n; i++) { keys[i] = asKeyOfLetter(letters[i]); if (!keys[i] && letters[i] != 'a') return AS_MISSING; }
    int count = 0;
    bool changed = false;
    int vn = asReplay(keys, n, result, count, &changed);
    if (vn != AS_MISSING) {
        if (rendered && renderedLen) {
            for (int i = 0; i < count; i++) rendered[i] = (result[i] & CHAR_CODE_MASK) ? (Uint16)(result[i] & 0xFFFF) : keyCodeToCharacter(result[i]);
            *renderedLen = count;
        }
        return vn;
    }
    if (!changed) {                      //plain syllables that look the same in Telex: cho, anh, ban
        vn = asVietnameseScore(letters);
        if (vn != AS_MISSING && rendered && renderedLen) { for (int i = 0; i < n; i++) rendered[i] = letters[i]; *renderedLen = n; }
    }
    return vn;
}


