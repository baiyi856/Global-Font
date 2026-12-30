// SPDX-License-Identifier: AGPL-3.0-or-later

#import <Foundation/Foundation.h>

BOOL fontpatch_needed(NSData *target, NSData *source);

BOOL fontpatch_source_usable(NSData *target, NSData *source, NSString **why);

NSData *fontpatch_adapt(NSData *target, NSData *source, NSString **errorOut, NSString **noteOut);

NSData *fontpatch_pack(NSArray<NSDictionary<NSString *, NSData *> *> *faces, BOOL collection);
