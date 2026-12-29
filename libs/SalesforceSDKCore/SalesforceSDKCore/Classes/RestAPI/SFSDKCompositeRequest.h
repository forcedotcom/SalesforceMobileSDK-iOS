/*
Copyright (c) 2019-present, salesforce.com, inc. All rights reserved.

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

#import <Foundation/Foundation.h>
#import <SalesforceSDKCore/SFRestRequest.h>
NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_NAME(CompositeSubRequest)
@interface SFSDKCompositeSubRequest : SFRestRequest
@property (nonatomic, copy) NSString *referenceId;
-(instancetype)initWithReferenceId:(NSString *)referenceId;
@end

NS_SWIFT_NAME(CompositeRequest)
@interface SFSDKCompositeRequest : SFRestRequest
@property (nonatomic, readonly) BOOL allOrNone;
/**
 * The value of `collateSubrequests` the request body states, or nil if the body does not state it (the API default then applies).
 * Set it through `CompositeRequestBuilder.setCollateSubrequests`.
 */
@property (nonatomic, strong, readonly, nullable) NSNumber *collateSubrequests;
@property (nonatomic, strong, readonly) NSArray<SFSDKCompositeSubRequest *> *allSubRequests;
@end

NS_SWIFT_NAME(CompositeRequestBuilder)
@interface SFSDKCompositeRequestBuilder : NSObject
-(SFSDKCompositeRequestBuilder *)setAllOrNone:(BOOL)allOrNone;
/**
 * States `collateSubrequests` in the body of the composite request. When true the server may run the sub-requests in any order
 * or in parallel; when false it runs them in the order listed. Not calling this method leaves the key out of the body, so the
 * default of the API version applies (existing behavior).
 * @param collateSubrequests Whether the server may collate the sub-requests.
 */
-(SFSDKCompositeRequestBuilder *)setCollateSubrequests:(BOOL)collateSubrequests;
-(SFSDKCompositeRequestBuilder *)addRequest:(SFRestRequest *)request referenceId:(NSString *)referenceId;
-(SFSDKCompositeRequestBuilder *)addRequest:(SFSDKCompositeSubRequest *)subRequest;
-(SFSDKCompositeRequest *)buildCompositeRequest:(NSString *)apiVersion;
@end

NS_ASSUME_NONNULL_END
