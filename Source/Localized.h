/*
 * SPDX-License-Identifier: MIT
 *
 * Browser's words in the user's language, from <Language>.lproj/
 * Localizable.strings. The key is the English text, which is also what
 * shows when a language has no translation.
 *
 * Used in place of NSLocalizedString because a web app (WebApp.h) is its
 * own main bundle, which holds no translations: they are its Browser's.
 *
 * Not for text that is stored or compared across launches (defaults keys,
 * identifiers), nor for errors handed to a page's scripts.
 */

#import <Foundation/Foundation.h>

NSString *LZString(NSString *key) __attribute__((format_arg(1)));
