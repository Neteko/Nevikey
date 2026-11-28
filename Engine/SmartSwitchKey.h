//
//  SmartSwitchKey.h
//  Nevikey (based on OpenKey)
//
//  Created by Tuyen on 8/13/19.
//  Copyright © 2019 Tuyen Mai. All rights reserved.
//  Modified by Tony Dinh (Vikey) and for Nevikey, 2026. Licensed under GPL-3.0.
//

#ifndef SmartSwitchKey_h
#define SmartSwitchKey_h

#include "DataType.h"
#include <string>

using namespace std;

void initSmartSwitchKey(const Byte* pData, const int& size);

/**
 * convert all data to save on disk
 */
void getSmartSwitchKeySaveData(vector<Byte>& outData);

/**
 * find and get language input method, if don't has set @currentInputMethod value for this app
 * return:
 * -1: don't have this bundleId
 * 0: English
 * 1: Vietnamese
 */
int getAppInputMethodStatus(const string& bundleId, const int& currentInputMethod);

/**
 * Set default language for this @bundleId
 */
void setAppInputMethodStatus(const string& bundleId, const int& language);

/**
 * Clear per-site entries (entries containing '|')
 */
void clearPerSiteSmartSwitchKeys();

/**
 * Clear all smart switch entries
 */
void clearAllSmartSwitchKeys();

#endif /* SmartSwitchKey_h */
