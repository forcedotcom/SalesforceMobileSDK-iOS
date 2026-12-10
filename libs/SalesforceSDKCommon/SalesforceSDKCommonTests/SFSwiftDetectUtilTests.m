/*
 Copyright (c) 2026-present, salesforce.com, inc. All rights reserved.
 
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

@import XCTest;
#import "SFSwiftDetectUtil.h"

// Implementation details of SFSwiftDetectUtil, declared here rather than in its (public) header
@interface SFSwiftDetectUtil (Testing)
+ (BOOL)isSwiftSymbol:(NSString *)symbol;
+ (BOOL)containsSwiftSymbol:(NSArray<NSString *> *)symbols;
+ (NSArray<NSString *> *)symbolsFromCallStack:(NSArray<NSString *> *)callStackSymbols;
@end

@interface SFSwiftDetectUtilTests : XCTestCase
@end

@implementation SFSwiftDetectUtilTests

- (void)testLegacySwiftPrefix {
    XCTAssertTrue([SFSwiftDetectUtil isSwiftSymbol:@"_TFC5MyApp3Foo3barfT_T_"]);
}

- (void)testModernSwiftPrefixes {
    XCTAssertTrue([SFSwiftDetectUtil isSwiftSymbol:@"$s1t3fooyyF"]);
    XCTAssertTrue([SFSwiftDetectUtil isSwiftSymbol:@"$S1t3fooyyF"]);
}

- (void)testDarwinUnderscorePrefixedSwiftSymbols {
    XCTAssertTrue([SFSwiftDetectUtil isSwiftSymbol:@"_$s1t3fooyyF"]);
    XCTAssertTrue([SFSwiftDetectUtil isSwiftSymbol:@"_$S1t3fooyyF"]);
}

- (void)testNonSwiftSymbols {
    XCTAssertFalse([SFSwiftDetectUtil isSwiftSymbol:@"-[Foo bar]"]);
    XCTAssertFalse([SFSwiftDetectUtil isSwiftSymbol:@"+[Foo bar]"]);
    XCTAssertFalse([SFSwiftDetectUtil isSwiftSymbol:@"main"]);
    XCTAssertFalse([SFSwiftDetectUtil isSwiftSymbol:@"start"]);
    XCTAssertFalse([SFSwiftDetectUtil isSwiftSymbol:@"_dispatch_call_block_and_release"]);
    XCTAssertFalse([SFSwiftDetectUtil isSwiftSymbol:@""]);
}

- (void)testContainsSwiftSymbol {
    // Arrays are built outside the XCTAssert macros since commas in literals would split macro arguments
    NSArray *mixedModern = @[@"-[Foo bar]", @"$s1t3fooyyF", @"main"];
    NSArray *mixedLegacy = @[@"main", @"_TFC5MyApp3Foo3barfT_T_"];
    NSArray *objcOnly = @[@"-[Foo bar]", @"main"];
    NSArray *empty = @[];
    XCTAssertTrue([SFSwiftDetectUtil containsSwiftSymbol:mixedModern]);
    XCTAssertTrue([SFSwiftDetectUtil containsSwiftSymbol:mixedLegacy]);
    XCTAssertFalse([SFSwiftDetectUtil containsSwiftSymbol:objcOnly]);
    XCTAssertFalse([SFSwiftDetectUtil containsSwiftSymbol:empty]);
}

- (void)testSymbolsFromCallStackExtractsFourthComponent {
    NSArray *stack = @[@"0   SalesforceSDKCommon   0x0000000100a1b2c4 +[SFSwiftDetectUtil isSwiftApp] + 52",
                       @"1   MyApp                 0x0000000100a1b2c4 $s5MyApp3fooyyF + 52",
                       @"2   libdispatch.dylib     0x000000018a1b2c4d _dispatch_call_block_and_release + 32"];
    NSArray *expected = @[@"+[SFSwiftDetectUtil", @"$s5MyApp3fooyyF", @"_dispatch_call_block_and_release"];
    XCTAssertEqualObjects([SFSwiftDetectUtil symbolsFromCallStack:stack], expected);
}

- (void)testSymbolsFromCallStackSkipsShortLines {
    NSArray *stack = @[@"", @"1 MyApp 0x1", @"2   MyApp   0x0000000100a1b2c4 main + 1"];
    XCTAssertEqualObjects([SFSwiftDetectUtil symbolsFromCallStack:stack], @[@"main"]);
}

- (void)testCallStackWithModernSwiftFrameIsDetected {
    NSArray *swiftStack = @[@"0   MyApp   0x0000000100a1b2c4 -[Foo bar] + 4", @"1   MyApp   0x0000000100a1b2c4 $s5MyApp3fooyyF + 52"];
    NSArray *objcStack = @[@"0   MyApp   0x0000000100a1b2c4 -[Foo bar] + 4", @"1   MyApp   0x0000000100a1b2c4 main + 52"];
    XCTAssertTrue([SFSwiftDetectUtil containsSwiftSymbol:[SFSwiftDetectUtil symbolsFromCallStack:swiftStack]]);
    XCTAssertFalse([SFSwiftDetectUtil containsSwiftSymbol:[SFSwiftDetectUtil symbolsFromCallStack:objcStack]]);
}

@end
