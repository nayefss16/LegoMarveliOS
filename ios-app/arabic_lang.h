// Bilingual Arabic / English localization helper for LegoMarveliOS.
#pragma once

#import <Foundation/Foundation.h>

namespace legomarvel_lang {

inline NSString* const kLanguageKey = @"AppLanguage";  // "ar" (default) or "en"

inline BOOL IsArabic() {
  NSString* stored = [NSUserDefaults.standardUserDefaults stringForKey:kLanguageKey];
  if (!stored || stored.length == 0) {
    return YES;  // Arabic localization mod enabled by default
  }
  return [stored isEqualToString:@"ar"];
}

inline void SetArabic(BOOL arabic) {
  [NSUserDefaults.standardUserDefaults setObject:(arabic ? @"ar" : @"en") forKey:kLanguageKey];
}

inline NSString* Tr(NSString* ar, NSString* en) {
  return IsArabic() ? ar : en;
}

}  // namespace legomarvel_lang
