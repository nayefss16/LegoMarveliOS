// Optional bilingual Arabic / English localization helper for LegoMarveliOS.
// Auto-detects the iPhone system language on first launch (Arabic on Arabic iOS devices,
// English on all others), and can be switched anytime in Settings.
#pragma once

#import <Foundation/Foundation.h>

namespace legomarvel_lang {

inline NSString* const kLanguageKey = @"AppLanguage";  // "ar" or "en" (auto-detected if unset)

inline BOOL IsArabic() {
  NSString* stored = [NSUserDefaults.standardUserDefaults stringForKey:kLanguageKey];
  if (stored && stored.length > 0) {
    return [stored isEqualToString:@"ar"];
  }
  NSString* sysLang = NSLocale.preferredLanguages.firstObject;
  return sysLang && [sysLang hasPrefix:@"ar"];
}

inline void SetArabic(BOOL arabic) {
  [NSUserDefaults.standardUserDefaults setObject:(arabic ? @"ar" : @"en") forKey:kLanguageKey];
}

inline NSString* Tr(NSString* ar, NSString* en) {
  return IsArabic() ? ar : en;
}

}  // namespace legomarvel_lang
