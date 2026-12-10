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

@implementation SFSwiftDetectUtil

+(BOOL)isSwiftSymbol:(NSString *)symbol {
    for (NSString *prefix in SFSwiftPrefixes()) {
        if ([symbol hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

+(BOOL)containsSwiftSymbol:(NSArray<NSString *> *)symbols {
    for (NSString *symbol in symbols) {
        if ([self isSwiftSymbol:symbol]) {
            return YES;
        }
    }
    return NO;
}

// Call stack lines look like: "3   MyApp   0x0000000100a1b2c4 $s5MyApp3fooyyF + 52"
// so the symbol name is the 4th whitespace separated component.
+(NSArray<NSString *> *)symbolsFromCallStack:(NSArray<NSString *> *)callStackSymbols {
    NSMutableArray<NSString *> *symbols = [NSMutableArray new];
    for (NSString* callStackSymbol in callStackSymbols) {
        NSArray *components = [[callStackSymbol componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (components.count >= 4) {
            [symbols addObject:components[3]];
        }
    }
    return symbols;
}

+(BOOL)isSwiftApp{
    
    /*
     Detects swift app based on Swift name mangling pattern:
     See: https://en.wikipedia.org/wiki/Name_mangling#Swift
     */
    return [self containsSwiftSymbol:[self symbolsFromCallStack:[NSThread callStackSymbols]]];
}

@end
