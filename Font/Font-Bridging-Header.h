//
//  Font-Bridging-Header.h
//  Font
//

@import UIKit;
#import <Foundation/Foundation.h>
#import "views/app/FontDocumentPicker.h"

#import "darksword.h"
#import "offsets.h"
#import "utils.h"
#import "vnode.h"
#import "apfs.h"
#import "vfs.h"
#import "sbx.h"

// iOS 27.0 - 27.2.1 ANE F2 backend (from lara-f2), Swift-facing entry points.
// Only f2-prefixed symbols are declared here; the legacy DarkSword symbols above
// stay exactly as they were for iOS 16.0 - 26.0.1.
#import "kexploit/f2/f2_bridge.h"

// On-device font table adapter from lara-f2 v1.0.28 (Cyanide, AGPL-3.0).
#import "classes/FontConversion/font_patcher.h"

#import <zlib.h>
