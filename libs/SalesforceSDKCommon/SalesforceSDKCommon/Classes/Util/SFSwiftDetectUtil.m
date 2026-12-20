/*
 Copyright (c) 2016-present, salesforce.com, inc. All rights reserved.
 
 Redistribution and use of this software in source and binary forms, with or without modification,
 are permitted provided that the following conditions are met:
 * Redistributions of source code must retain the above copyright notice, this list of conditions
 and the following disclaimer.
 * Redistributions in binary form must reproduce the above copyright notice, this list of
 conditions and the following disclaimer in the documentation and/or other materials provided
 with the distribution.
 * Neither the name of salesforce.com, inc. nor the names of its contributors may be used to
 endorse or promote products derived from this software without specific prior written
 permission of salesforce.com, inc.
 
 THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR
 IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
 FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
 CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
 WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY
 WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#import "SFSwiftDetectUtil.h"
#import <dlfcn.h>

// Swift mangling prefixes:
// _T       Swift 3 to 4.1
// $s, $S   Swift 4.2+ (and 4.2 to 5.0 dev builds)
// _$s, _$S same as above, with the extra leading underscore Darwin adds to C-level symbol names
static NSArray<NSString *> *SFSwiftPrefixes(void) {
    static NSArray<NSString *> *prefixes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        prefixes = @[@"_T", @"$s", @"$S", @"_$s", @"_$S"];
    });
    return prefixes;
}

// Call stack lines look like: "3   MyApp   0x0000000100a1b2c4 $s5MyApp3fooyyF + 52"
// The image name can contain spaces ("My App"), so the frame is parsed relative to the hex address.
static NSRegularExpression *SFFrameRegex(void) {
    static NSRegularExpression *regex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"^\\s*\\d+\\s+(.+?)\\s+(0x[0-9a-fA-F]+)\\s+(\\S.*?)(?:\\s+\\+\\s+\\d+)?\\s*$" options:0 error:nil];
    });
    return regex;
}

@implementation SFSwiftDetectUtil

+(BOOL)isSwiftSymbol:(NSString *)symbol {
    for (NSString *prefix in SFSwiftPrefixes()) {
        if ([symbol hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

+(BOOL)parseCallStackFrame:(NSString *)frame image:(NSString * _Nullable * _Nullable)image address:(uintptr_t *)address symbol:(NSString * _Nullable * _Nullable)symbol {
    NSTextCheckingResult *match = [SFFrameRegex() firstMatchInString:frame options:0 range:NSMakeRange(0, frame.length)];
    if (!match) {
        return NO;
    }
    if (image) {
        *image = [frame substringWithRange:[match rangeAtIndex:1]];
    }
    if (address) {
        *address = (uintptr_t)strtoull([[frame substringWithRange:[match rangeAtIndex:2]] UTF8String], NULL, 16);
    }
    if (symbol) {
        *symbol = [frame substringWithRange:[match rangeAtIndex:3]];
    }
    return YES;
}

// "System" images are the OS and the Swift runtime. Their Swift frames say nothing about the app's language.
// Covers device paths (/System, /usr/lib) and the simulator runtime (…/RuntimeRoot/…).
+(BOOL)isSystemImagePath:(NSString *)path {
    return [path hasPrefix:@"/System/"] || [path hasPrefix:@"/usr/"] || [path hasPrefix:@"/Library/"]
        || [path containsString:@"/RuntimeRoot/"];
}

// Single pass with early exit: stops at the first Swift frame that belongs to a non-system image.
// isSystemImage tells whether the frame's image is a system image (only asked for Swift frames).
+(BOOL)callStackContainsAppSwiftSymbol:(NSArray<NSString *> *)callStackSymbols isSystemImage:(BOOL (^)(NSString *image, uintptr_t address))isSystemImage {
    for (NSString *frame in callStackSymbols) {
        NSString *image = nil;
        NSString *symbol = nil;
        uintptr_t address = 0;
        if ([self parseCallStackFrame:frame image:&image address:&address symbol:&symbol]
            && [self isSwiftSymbol:symbol]
            && !isSystemImage(image, address)) {
            return YES;
        }
    }
    return NO;
}

+(BOOL)isSwiftApp{
    
    /*
     Detects swift app based on Swift name mangling pattern:
     See: https://en.wikipedia.org/wiki/Name_mangling#Swift
     Swift frames from system images (OS frameworks, Swift runtime) are ignored.
     */
    return [self callStackContainsAppSwiftSymbol:[NSThread callStackSymbols] isSystemImage:^BOOL(NSString *image, uintptr_t address) {
        Dl_info info;
        if (dladdr((const void *)address, &info) && info.dli_fname) {
            return [self isSystemImagePath:[NSString stringWithUTF8String:info.dli_fname]];
        }
        return NO;
    }];
}

@end
