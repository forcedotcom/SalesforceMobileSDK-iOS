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
+ (BOOL)parseCallStackFrame:(NSString *)frame image:(NSString * _Nullable * _Nullable)image address:(uintptr_t *)address symbol:(NSString * _Nullable * _Nullable)symbol;
+ (BOOL)isSystemImagePath:(NSString *)path;
+ (BOOL)callStackContainsAppSwiftSymbol:(NSArray<NSString *> *)callStackSymbols isSystemImage:(BOOL (^)(NSString *image, uintptr_t address))isSystemImage;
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

- (void)testParseFrameExtractsImageAddressAndSymbol {
    NSString *image = nil, *symbol = nil;
    uintptr_t address = 0;
    XCTAssertTrue([SFSwiftDetectUtil parseCallStackFrame:@"1   MyApp                 0x0000000100a1b2c4 $s5MyApp3fooyyF + 52" image:&image address:&address symbol:&symbol]);
    XCTAssertEqualObjects(image, @"MyApp");
    XCTAssertEqual(address, (uintptr_t)0x0000000100a1b2c4);
    XCTAssertEqualObjects(symbol, @"$s5MyApp3fooyyF");
}

- (void)testParseFrameWithMultiWordImageName {
    NSString *image = nil, *symbol = nil;
    uintptr_t address = 0;
    XCTAssertTrue([SFSwiftDetectUtil parseCallStackFrame:@"2   My App   0x0000000100a1b2c4 $s5MyApp3fooyyF + 52" image:&image address:&address symbol:&symbol]);
    XCTAssertEqualObjects(image, @"My App");
    XCTAssertEqualObjects(symbol, @"$s5MyApp3fooyyF");
}

- (void)testParseFrameKeepsObjcSymbolWithSpaces {
    NSString *symbol = nil;
    XCTAssertTrue([SFSwiftDetectUtil parseCallStackFrame:@"0   MyApp   0x0000000100a1b2c4 -[Foo bar] + 4" image:nil address:nil symbol:&symbol]);
    XCTAssertEqualObjects(symbol, @"-[Foo bar]");
}

- (void)testParseFrameRejectsMalformedLines {
    XCTAssertFalse([SFSwiftDetectUtil parseCallStackFrame:@"" image:nil address:nil symbol:nil]);
    XCTAssertFalse([SFSwiftDetectUtil parseCallStackFrame:@"1 MyApp 0x1" image:nil address:nil symbol:nil]);
    XCTAssertFalse([SFSwiftDetectUtil parseCallStackFrame:@"not a frame" image:nil address:nil symbol:nil]);
}

- (void)testSystemImagePaths {
    XCTAssertTrue([SFSwiftDetectUtil isSystemImagePath:@"/usr/lib/swift/libswiftCore.dylib"]);
    XCTAssertTrue([SFSwiftDetectUtil isSystemImagePath:@"/System/Library/Frameworks/SwiftUI.framework/SwiftUI"]);
    XCTAssertTrue([SFSwiftDetectUtil isSystemImagePath:@"/Users/me/Library/Developer/CoreSimulator/Devices/X/data/RuntimeRoot/System/Library/Frameworks/UIKit"]);
    XCTAssertFalse([SFSwiftDetectUtil isSystemImagePath:@"/private/var/containers/Bundle/Application/X/My.app/My"]);
    XCTAssertFalse([SFSwiftDetectUtil isSystemImagePath:@"/private/var/containers/Bundle/Application/X/My.app/Frameworks/Dep.framework/Dep"]);
}

- (void)testAppSwiftFrameIsDetected {
    NSArray *swiftStack = @[@"0   MyApp   0x0000000100a1b2c4 -[Foo bar] + 4", @"1   MyApp   0x0000000100a1b2c4 $s5MyApp3fooyyF + 52"];
    XCTAssertTrue([SFSwiftDetectUtil callStackContainsAppSwiftSymbol:swiftStack isSystemImage:^BOOL(NSString *image, uintptr_t address) { return NO; }]);
}

- (void)testObjcOnlyStackIsNotSwift {
    NSArray *objcStack = @[@"0   MyApp   0x0000000100a1b2c4 -[Foo bar] + 4", @"1   MyApp   0x0000000100a1b2c4 main + 52"];
    XCTAssertFalse([SFSwiftDetectUtil callStackContainsAppSwiftSymbol:objcStack isSystemImage:^BOOL(NSString *image, uintptr_t address) { return NO; }]);
}

- (void)testSwiftFrameInMultiWordImageIsDetected {
    NSArray *stack = @[@"0   My App   0x0000000100a1b2c4 $s5MyApp3fooyyF + 52"];
    XCTAssertTrue([SFSwiftDetectUtil callStackContainsAppSwiftSymbol:stack isSystemImage:^BOOL(NSString *image, uintptr_t address) { return NO; }]);
}

- (void)testSwiftFramesFromSystemImagesAreIgnored {
    // An Objective-C app whose stack only has Swift frames from the OS / Swift runtime must not report SW
    NSArray *stack = @[@"0   MyApp          0x0000000100a1b2c4 -[Foo bar] + 4",
                       @"1   SwiftUI        0x000000018a1b2c4d $s7SwiftUI4ViewPAAE4bodyyyF + 32",
                       @"2   libswiftCore   0x000000018a1b2c4e $sSS5countSivg + 8"];
    BOOL (^isSystem)(NSString *, uintptr_t) = ^BOOL(NSString *image, uintptr_t address) {
        return [image isEqualToString:@"SwiftUI"] || [image isEqualToString:@"libswiftCore"];
    };
    XCTAssertFalse([SFSwiftDetectUtil callStackContainsAppSwiftSymbol:stack isSystemImage:isSystem]);
}

- (void)testSwiftFrameFromAppImageIsDetectedEvenWithSystemSwiftFrames {
    NSArray *stack = @[@"0   SwiftUI   0x000000018a1b2c4d $s7SwiftUI4ViewPAAE4bodyyyF + 32",
                       @"1   MyApp     0x0000000100a1b2c4 $s5MyApp3fooyyF + 52"];
    BOOL (^isSystem)(NSString *, uintptr_t) = ^BOOL(NSString *image, uintptr_t address) { return [image isEqualToString:@"SwiftUI"]; };
    XCTAssertTrue([SFSwiftDetectUtil callStackContainsAppSwiftSymbol:stack isSystemImage:isSystem]);
}

- (void)testStopsAtFirstSwiftFrame {
    NSArray *stack = @[@"0   MyApp   0x0000000100a1b2c4 $s5MyApp3fooyyF + 52", @"1   MyApp   0x0000000100a1b2c4 main + 4"];
    __block NSUInteger asked = 0;
    XCTAssertTrue([SFSwiftDetectUtil callStackContainsAppSwiftSymbol:stack isSystemImage:^BOOL(NSString *image, uintptr_t address) { asked++; return NO; }]);
    XCTAssertEqual(asked, 1u);
}

@end
