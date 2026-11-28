//
//  SmartSwitchKey.cpp
//  Nevikey (based on OpenKey)
//
//  Created by Tuyen on 8/13/19.
//  Copyright © 2019 Tuyen Mai. All rights reserved.
//  Modified by Tony Dinh (Vikey) and for Nevikey, 2026. Licensed under GPL-3.0.
//

#include "SmartSwitchKey.h"
#include <map>
#include <list>
#include <set>
#include <algorithm>
#include <iostream>
#include <memory.h>

//main data, i use `map` because it has O(Log(n))
static map<string, Int8> _smartSwitchKeyData;
static list<string> _smartSwitchLru;
static const size_t MAX_SMART_SWITCH_ENTRIES = 500;
static const Uint16 MAX_SERIALIZE_ENTRIES = 1000;
static string _cacheKey = ""; //use cache for faster
static Int8 _cacheData = 0; //use cache for faster
static bool _cacheValid = false;

void initSmartSwitchKey(const Byte* pData, const int& size) {
    _smartSwitchKeyData.clear();
    _smartSwitchLru.clear();
    _cacheKey = "";
    _cacheData = 0;
    _cacheValid = false;
    if (pData == NULL || size < 2) return;
    Uint16 count = 0;
    Uint32 cursor = 0;
    memcpy(&count, pData + cursor, 2);
    cursor += 2;

    Uint8 bundleIdSize;
    Uint8 value;
    for (int i = 0; i < count && cursor < (Uint32)size; i++) {
        bundleIdSize = pData[cursor++];
        if (cursor + bundleIdSize >= (Uint32)size) break; //truncated or corrupt: don't read past the data
        string bundleId((char*)pData + cursor, bundleIdSize);
        cursor += bundleIdSize;
        value = pData[cursor++];
        if (bundleId.empty()) continue;
        if (value != 0 && value != 1) continue; // reject invalid/corrupt values (e.g. 0xFF -> -1)

        // Deduplicate: If already seen, skip to prevent duplicates
        if (_smartSwitchKeyData.find(bundleId) != _smartSwitchKeyData.end()) {
            continue;
        }

        // Cap at MAX_SMART_SWITCH_ENTRIES (500)
        if (_smartSwitchKeyData.size() >= MAX_SMART_SWITCH_ENTRIES) {
            break; // Since data is in MRU-to-LRU order, we already kept the most recent entries
        }

        _smartSwitchKeyData[bundleId] = (Int8)value;
        // Use push_back to preserve MRU-to-LRU order across restarts
        _smartSwitchLru.push_back(bundleId);
    }
}

void getSmartSwitchKeySaveData(vector<Byte>& outData) {
    outData.clear();
    Uint16 count = 0;
    outData.push_back(0); //the count, filled in below
    outData.push_back(0);
    
    // Save in LRU order (most recently used first), capped at MAX_SERIALIZE_ENTRIES (1000)
    std::set<string> seen;
    for (std::list<string>::iterator it = _smartSwitchLru.begin(); it != _smartSwitchLru.end(); ++it) {
        if (count >= MAX_SERIALIZE_ENTRIES) break;
        if (it->length() > 255) continue; //the length is one byte: a longer key ("app|host") would break every entry after it
        if (!seen.insert(*it).second) continue; // Prevent duplicates in output
        std::map<string, Int8>::iterator mapIt = _smartSwitchKeyData.find(*it);
        if (mapIt == _smartSwitchKeyData.end()) continue;
        outData.push_back((Byte)it->length());
        for (size_t j = 0; j < it->length(); j++) {
            outData.push_back((Byte)(*it)[j]);
        }
        outData.push_back((Byte)mapIt->second);
        count++;
    }
    outData[0] = (Byte)(count & 0xFF);
    outData[1] = (Byte)((count >> 8) & 0xFF);
}

void clearPerSiteSmartSwitchKeys() {
    _cacheKey = "";
    _cacheData = 0;
    _cacheValid = false;
    // Erase all keys containing '|' from the map
    for (auto it = _smartSwitchKeyData.begin(); it != _smartSwitchKeyData.end(); ) {
        if (it->first.find('|') != string::npos) {
            it = _smartSwitchKeyData.erase(it);
        } else {
            ++it;
        }
    }
    // Remove all keys containing '|' from the LRU list
    _smartSwitchLru.remove_if([](const string& key) {
        return key.find('|') != string::npos;
    });
}

void clearAllSmartSwitchKeys() {
    _smartSwitchKeyData.clear();
    _smartSwitchLru.clear();
    _cacheKey = "";
    _cacheData = 0;
    _cacheValid = false;
}

int getAppInputMethodStatus(const string& bundleId, const int& currentInputMethod) {
    if (bundleId.empty()) {
        return -1;
    }
    if (_cacheValid && _cacheKey.compare(bundleId) == 0) {
        return _cacheData;
    }
    std::map<string, Int8>::iterator it = _smartSwitchKeyData.find(bundleId);
    if (it != _smartSwitchKeyData.end()) {
        _cacheKey = bundleId;
        _cacheData = it->second;
        _cacheValid = true;
        _smartSwitchLru.remove(bundleId);
        _smartSwitchLru.push_front(bundleId);
        return _cacheData;
    }
    _cacheKey = bundleId;
    _cacheData = currentInputMethod;
    _cacheValid = true;
    if (_smartSwitchKeyData.size() >= MAX_SMART_SWITCH_ENTRIES && !_smartSwitchLru.empty()) {
        string oldest = _smartSwitchLru.back();
        _smartSwitchLru.pop_back();
        _smartSwitchKeyData.erase(oldest);
    }
    _smartSwitchKeyData[bundleId] = _cacheData;
    _smartSwitchLru.push_front(bundleId);
    return -1;
}

void setAppInputMethodStatus(const string& bundleId, const int& language) {
    if (bundleId.empty()) {
        return;
    }
    if (_smartSwitchKeyData.find(bundleId) == _smartSwitchKeyData.end()) {
        if (_smartSwitchKeyData.size() >= MAX_SMART_SWITCH_ENTRIES && !_smartSwitchLru.empty()) {
            string oldest = _smartSwitchLru.back();
            _smartSwitchLru.pop_back();
            _smartSwitchKeyData.erase(oldest);
        }
    } else {
        _smartSwitchLru.remove(bundleId);
    }
    _smartSwitchKeyData[bundleId] = language;
    _smartSwitchLru.push_front(bundleId);
    _cacheKey = bundleId;
    _cacheData = language;
    _cacheValid = true;
}
