#include <cassert>
#include <iostream>
#include <string>
#include <vector>
#include "Engine.h"
#include "Vietnamese.h"
#include "SmartSwitchKey.h"
#include "mac.h"

// Required engine globals
int vLanguage = 1;
int vSwitchKeyStatus = 0x7A000206;
int vCheckSpelling = 1;
int vUseModernOrthography = 1;
int vRestoreIfWrongSpelling = 1;
int vUseSmartSwitchKey = 1;
int vOtherLanguage = 1;
int vAutoSwitchByTyping = 1;
int vPerformLayoutCompat = 0;

namespace {

std::string utf16ToUtf8(const std::vector<uint16_t>& units) {
    std::string out;
    for (uint16_t u : units) {
        if (u < 0x80) {
            out.push_back(static_cast<char>(u));
        } else if (u < 0x800) {
            out.push_back(static_cast<char>(0xC0 | (u >> 6)));
            out.push_back(static_cast<char>(0x80 | (u & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xE0 | (u >> 12)));
            out.push_back(static_cast<char>(0x80 | ((u >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (u & 0x3F)));
        }
    }
    return out;
}

uint16_t charKeyCode(char c, bool* outShift) {
    *outShift = false;
    if (c >= 'A' && c <= 'Z') {
        *outShift = true;
        c = static_cast<char>(c - 'A' + 'a');
    }
    switch (c) {
        case 'a': return KEY_A; case 'b': return KEY_B; case 'c': return KEY_C; case 'd': return KEY_D;
        case 'e': return KEY_E; case 'f': return KEY_F; case 'g': return KEY_G; case 'h': return KEY_H;
        case 'i': return KEY_I; case 'j': return KEY_J; case 'k': return KEY_K; case 'l': return KEY_L;
        case 'm': return KEY_M; case 'n': return KEY_N; case 'o': return KEY_O; case 'p': return KEY_P;
        case 'q': return KEY_Q; case 'r': return KEY_R; case 's': return KEY_S; case 't': return KEY_T;
        case 'u': return KEY_U; case 'v': return KEY_V; case 'w': return KEY_W; case 'x': return KEY_X;
        case 'y': return KEY_Y; case 'z': return KEY_Z;
        case ' ': return KEY_SPACE;
        case '[': return KEY_LEFT_BRACKET;
        case ']': return KEY_RIGHT_BRACKET;
        case ',': return KEY_COMMA;
        case '.': return KEY_DOT;
        case ';': return KEY_SEMICOLON;
        case '<': return KEY_DELETE;
        default: assert(false && "Unsupported char in test harness"); return 0;
    }
}

std::string typeInVMode(const std::string& input) {
    vKeyHookState* pData = static_cast<vKeyHookState*>(vKeyInit());
    startNewSession();
    vSetCheckSpelling();
    vResetReplayCache();

    std::vector<uint16_t> screen;
    bool enAfterDouble = false;
    Uint32 doubleKeys[MAX_BUFF];
    int doubleCount = 0;

    for (char ch : input) {
        bool shift = false;
        uint16_t kc = charKeyCode(ch, &shift);
        if (enAfterDouble) {
            if ((kc >= KEY_A && kc <= KEY_Z) || ch != ' ') {
                bool isLetter = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z');
                if (isLetter && doubleCount < MAX_BUFF - 2) {
                    doubleKeys[doubleCount++] = kc | (shift ? CAPS_MASK : 0);
                    screen.push_back(static_cast<uint16_t>(ch));
                    continue;
                }
            }
            bool fixed = (ch == ' ' || ch == ',' || ch == '.') && vAutoSwitchFixDoubledKey(doubleKeys, doubleCount);
            enAfterDouble = false;
            doubleCount = 0;
            if (fixed) {
                for (int i = 0; i < pData->backspaceCount && !screen.empty(); i++) screen.pop_back();
                for (int k = pData->newCharCount - 1; k >= 0; k--) {
                    Uint32 data = pData->charData[k];
                    uint16_t u = (data & CHAR_CODE_MASK) ? static_cast<uint16_t>(data & 0xFFFF) : keyCodeToCharacter(data);
                    screen.push_back(u);
                }
                screen.push_back(static_cast<uint16_t>(ch));
                startNewSession();
                continue;
            }
            screen.push_back(static_cast<uint16_t>(ch));
            startNewSession();
            continue;
        }

        vAutoSwitchRequest = -1;
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, kc, shift ? 1 : 0, false);

        if (pData->code == vDoNothing) {
            uint16_t raw = keyCodeToCharacter(kc | (shift ? CAPS_MASK : 0));
            if (raw != 0) screen.push_back(raw);
            continue;
        }
        if (pData->code == vWillProcess || pData->code == vRestore || pData->code == vRestoreAndStartNewSession) {
            for (int i = 0; i < pData->backspaceCount && !screen.empty(); i++) screen.pop_back();
            for (int k = pData->newCharCount - 1; k >= 0; k--) {
                Uint32 data = pData->charData[k];
                uint16_t u = (data & CHAR_CODE_MASK) ? static_cast<uint16_t>(data & 0xFFFF) : keyCodeToCharacter(data);
                screen.push_back(u);
            }
            if (pData->code == vRestore || pData->code == vRestoreAndStartNewSession) {
                uint16_t raw = keyCodeToCharacter(kc | (shift ? CAPS_MASK : 0));
                if (raw != 0) screen.push_back(raw);
            }
            if (pData->code == vRestoreAndStartNewSession) {
                startNewSession();
            }
            if (vAutoSwitchRequest == 0) {
                vAutoSwitchRequest = -1;
                bool isLetter = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z');
                if (isLetter) {
                    startNewSession();
                    enAfterDouble = true;
                    doubleCount = 0;
                }
            }
            // Mirror Nevikey 1.0 invariant: Engine never switches V -> E
            assert(vLanguage == 1);
        }
    }
    return utf16ToUtf8(screen);
}

void testWAndBracketsPreserved() {
    assert(typeInVMode("w ") == "w ");
    assert(typeInVMode("web ") == "web ");
    assert(typeInVMode("[a] ") == "[a] ");
    assert(typeInVMode("[tieesng] ") == "[tiếng] ");
    assert(typeInVMode("trawsng ") == "trắng ");
    assert(typeInVMode("nuowcs ") == "nước ");
    assert(typeInVMode("ddi chowi ") == "đi chơi ");
    std::cout << "  [PASS] w standalone & [] brackets preserved, uw/ow/aw Telex works\n";
}

void testVietnameseTelexFeatures() {
    assert(typeInVMode("tieesng Vieetj ") == "tiếng Việt ");
    assert(typeInVMode("hoaf ") == "hoà ");
    assert(typeInVMode("zui zer ") == "zui zẻ ");
    assert(typeInVMode("ddang ") == "đang ");
    std::cout << "  [PASS] Vietnamese Telex diacritics, modern orthography, teencode\n";
}

void testBilingualAutoRestoreInVMode() {
    vLanguage = 1;
    vAutoSwitchByTyping = 1;
    assert(typeInVMode("view ") == "view ");
    assert(typeInVMode("windows ") == "windows ");
    assert(typeInVMode("system ") == "system ");
    assert(typeInVMode("how do ") == "how do ");
    assert(typeInVMode("mixxed ") == "mixed ");
    assert(vLanguage == 1);
    std::cout << "  [PASS] Bilingual auto-restore in V mode preserves English & stays V\n";
}

void testSmartSwitchAndClearSiteKeys() {
    initSmartSwitchKey(nullptr, 0);
    setAppInputMethodStatus("com.apple.Safari", 0);
    setAppInputMethodStatus("com.apple.Notes", 1);
    setAppInputMethodStatus("com.google.Chrome|#deadbeef", 0);

    assert(getAppInputMethodStatus("com.apple.Safari", 1) == 0);
    assert(getAppInputMethodStatus("com.apple.Notes", 0) == 1);

    clearPerSiteSmartSwitchKeys();
    assert(getAppInputMethodStatus("com.apple.Safari", 1) == 0);
    assert(getAppInputMethodStatus("com.apple.Notes", 0) == 1);
    assert(getAppInputMethodStatus("com.google.Chrome|#deadbeef", 1) == -1);
    std::cout << "  [PASS] SmartSwitch per-app memory & legacy per-site cleanup\n";
}

void testLongStreamMemoryBounds() {
    vLanguage = 1;
    vKeyInit();
    startNewSession();

    // 1,000 unbroken letters -> bounded overflow buffer, Backspaces + Space stay safe
    for (int i = 0; i < 1000; i++) {
        vAutoSwitchRequest = -1;
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, KEY_A, 0, false);
    }
    for (int i = 0; i < 200; i++) {
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, KEY_DELETE, 0, false);
    }
    vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, KEY_SPACE, 0, false);

    // 1,000 unbroken punctuation chars -> bounded _specialChar buffer
    for (int i = 0; i < 1000; i++) {
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, KEY_COMMA, 0, false);
    }
    for (int i = 0; i < 200; i++) {
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, KEY_DELETE, 0, false);
    }
    vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, KEY_SPACE, 0, false);

    assert(vLanguage == 1);
    assert(typeInVMode("vieetj ") == "việt ");
    std::cout << "  [PASS] Bounded overflow buffers on 1,000-key letter/punctuation stress streams\n";
}

std::string feedAfterSync(const std::vector<uint16_t>& initialUTF16, const std::string& keys) {
    vKeyHookState* pData = static_cast<vKeyHookState*>(vKeyInit());
    vLanguage = 1;
    vCheckSpelling = 1;
    vUseModernOrthography = 1;
    vRestoreIfWrongSpelling = 1;
    vAutoSwitchByTyping = 1;
    vTeencode = 1;
    vSetCheckSpelling();
    vResetReplayCache();

    bool synced = vKeySyncCurrentWordFromUTF16(initialUTF16.data(), static_cast<int>(initialUTF16.size()), false, true);
    assert(synced);

    std::vector<uint16_t> screen = initialUTF16;
    for (char ch : keys) {
        bool shift = false;
        uint16_t kc = charKeyCode(ch, &shift);
        vAutoSwitchRequest = -1;
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, kc, shift ? 1 : 0, false);
        if (pData->code == vDoNothing) {
            uint16_t raw = keyCodeToCharacter(kc | (shift ? CAPS_MASK : 0));
            if (raw != 0) screen.push_back(raw);
        } else if (pData->code == vWillProcess || pData->code == vRestore || pData->code == vRestoreAndStartNewSession) {
            for (int i = 0; i < pData->backspaceCount && !screen.empty(); i++) screen.pop_back();
            for (int k = pData->newCharCount - 1; k >= 0; k--) {
                Uint32 data = pData->charData[k];
                uint16_t u = (data & CHAR_CODE_MASK) ? static_cast<uint16_t>(data & 0xFFFF) : keyCodeToCharacter(data);
                screen.push_back(u);
            }
            if (pData->code == vRestore || pData->code == vRestoreAndStartNewSession) {
                uint16_t raw = keyCodeToCharacter(kc | (shift ? CAPS_MASK : 0));
                if (raw != 0) screen.push_back(raw);
            }
            if (pData->code == vRestoreAndStartNewSession) {
                startNewSession();
            }
        }
    }
    return utf16ToUtf8(screen);
}

void testSyncCurrentWordFromUTF16() {
    assert(feedAfterSync({0x0111, 0x00F4, 'n'}, "gf") == "đồng");
    assert(feedAfterSync({'h', 'o'}, "oms") == "hốm");
    assert(feedAfterSync({'h', 'i', 'n', 'h'}, "f") == "hình");
    assert(feedAfterSync({'t', 'r', 0x01B0, 0x01A1, 'n'}, "gf") == "trường");
    assert(feedAfterSync({0x0110, 0x00F4, 'n'}, "gf") == "Đồng");
    assert(feedAfterSync({}, "dd") == "đ");
    std::cout << "  [PASS] vKeySyncCurrentWordFromUTF16 rebuilds Vietnamese word & key states cleanly\n";
}

std::string typeWithBackspace(const std::string& input) {
    vKeyHookState* pData = static_cast<vKeyHookState*>(vKeyInit());
    startNewSession();
    vSetCheckSpelling();
    vResetReplayCache();

    std::vector<uint16_t> screen;
    for (char ch : input) {
        bool shift = false;
        uint16_t kc = charKeyCode(ch, &shift);
        vAutoSwitchRequest = -1;
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, kc, shift ? 1 : 0, false);

        if (ch == '<') {
            if (!screen.empty()) screen.pop_back();
            if (pData->code == vWillProcess || pData->code == vRestore) {
                for (int i = 0; i < pData->backspaceCount && !screen.empty(); i++) screen.pop_back();
                for (int k = pData->newCharCount - 1; k >= 0; k--) {
                    Uint32 data = pData->charData[k];
                    uint16_t u = (data & CHAR_CODE_MASK) ? static_cast<uint16_t>(data & 0xFFFF) : keyCodeToCharacter(data);
                    if (u != 0) screen.push_back(u);
                }
            }
            continue;
        }

        if (pData->code == vDoNothing) {
            uint16_t raw = keyCodeToCharacter(kc | (shift ? CAPS_MASK : 0));
            if (raw != 0) screen.push_back(raw);
            continue;
        }
        if (pData->code == vWillProcess || pData->code == vRestore || pData->code == vRestoreAndStartNewSession) {
            for (int i = 0; i < pData->backspaceCount && !screen.empty(); i++) screen.pop_back();
            for (int k = pData->newCharCount - 1; k >= 0; k--) {
                Uint32 data = pData->charData[k];
                uint16_t u = (data & CHAR_CODE_MASK) ? static_cast<uint16_t>(data & 0xFFFF) : keyCodeToCharacter(data);
                if (u != 0) screen.push_back(u);
            }
            if (pData->code == vRestore || pData->code == vRestoreAndStartNewSession) {
                uint16_t raw = keyCodeToCharacter(kc | (shift ? CAPS_MASK : 0));
                if (raw != 0) screen.push_back(raw);
            }
            if (pData->code == vRestoreAndStartNewSession) {
                startNewSession();
            }
            assert(vLanguage == 1);
        }
    }
    return utf16ToUtf8(screen);
}

void testBackspaceAndMidWordFixes() {
    vLanguage = 1;
    vCheckSpelling = 1;
    vUseModernOrthography = 1;
    vRestoreIfWrongSpelling = 1;
    vAutoSwitchByTyping = 1;
    vTeencode = 1;
    vSetCheckSpelling();

    // Bug #3: Delayed-mark single Backspace keeps KeyStates synced with TypingWord
    assert(typeWithBackspace("beens< ") == "bế ");
    assert(typeWithBackspace("teets< ") == "tế ");
    assert(typeWithBackspace("toots< ") == "tố ");
    assert(typeWithBackspace("beens<p ") == "bếp ");
    assert(typeWithBackspace("toons< ") == "tố ");
    assert(typeWithBackspace("toons<s") == "toos");
    assert(typeWithBackspace("dduowcj<<ongf ") == "đường ");
    assert(typeWithBackspace("tesm<t ") == "test ");
    assert(typeWithBackspace("seemex<d ") == "seemed ");

    // Bug #1b: Deleting a prefix down to empty or back to trailing space/opening delimiter resets _asWordStartOk
    assert(typeWithBackspace("abc.<<<<how ") == "how ");
    assert(typeWithBackspace("a .<how ") == "a how ");
    assert(typeWithBackspace("a b.<<how ") == "a how ");

    // Optional #7: delayed 'w' on uom/uop/uot
    assert(typeInVMode("buomw ") == "bươm ");
    assert(typeInVMode("cuopws ") == "cướp ");
    assert(typeInVMode("luotws ") == "lướt ");

    // Bug #5: With spelling check off, Backspace clears tempDisableKey
    vCheckSpelling = 0;
    vSetCheckSpelling();
    assert(typeWithBackspace("aaa<s") == "á");
    vCheckSpelling = 1;
    vSetCheckSpelling();

    // Bug #6: checkGrammar(0) must not overwrite vRestore / set extCode = 4
    vKeyHookState* pData = static_cast<vKeyHookState*>(vKeyInit());
    startNewSession();
    vResetReplayCache();
    for (uint16_t kc : {KEY_T, KEY_U, KEY_A, KEY_A, KEY_S, KEY_N}) {
        vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, kc, 0, false);
    }
    vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, KEY_A, 0, false);
    assert(pData->code == vRestore);
    assert(pData->extCode != 4);

    // Bug #7: Missing delayed 'd' and 'w' rimes (while preserving English "dyed")
    assert(typeInVMode("diudf ") == "đìu ");
    assert(typeInVMode("dimdf ") == "đìm ");
    assert(typeInVMode("dipdj ") == "địp ");
    assert(typeInVMode("duowmdj ") == "đượm ");
    assert(typeInVMode("doachdj ") == "đoạch ");
    assert(typeInVMode("hupws ") == "hứp ");
    assert(typeInVMode("dyed ") == "dyed ");

    std::cout << "  [PASS] Backspace KeyStates resync, tempDisable clear, checkGrammar guard, & delayed d/w rimes\n";
}

} // namespace

int main() {
    testWAndBracketsPreserved();
    testVietnameseTelexFeatures();
    testBilingualAutoRestoreInVMode();
    testSmartSwitchAndClearSiteKeys();
    testLongStreamMemoryBounds();
    testSyncCurrentWordFromUTF16();
    testBackspaceAndMidWordFixes();
    return 0;
}
