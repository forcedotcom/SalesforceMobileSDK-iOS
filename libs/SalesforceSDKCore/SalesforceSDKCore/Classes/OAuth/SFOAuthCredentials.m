/*
 Copyright (c) 2011-present, salesforce.com, inc. All rights reserved.
 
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

#import "SFOAuthCredentials+Internal.h"
/*
 TEMPORARY REVIEW WALKTHROUGH: Invalidate checks before Salesforce or Mobile
 SDK credential identifiers change
 The private Swift declaration lets setters invalidate this credential object's
 previous AppAttestationRequestValidity before changing its Salesforce
 authentication host, configured Salesforce OAuth client ID or Mobile SDK
 identifier for this set of credentials.
 END TEMPORARY REVIEW WALKTHROUGH
 */
#import <SalesforceSDKCore/SalesforceSDKCore-Swift.h>

@interface SFSDKAppAttestation (AppAttestationCredentialChanges)
/// Invalidates App Attestation checks for the supplied OAuthCredentials
/// object.
///
/// - Parameter credentials: OAuthCredentials object whose issued App
/// Attestation validity checks are invalidated.
+ (void)invalidateAppAttestationCredentialChecks:(SFOAuthCredentials *)credentials;
@end

#import "SFSDKOAuth2+Internal.h"
#import "SFSDKOAuthConstants.h"

static NSString * const kSFOAuthArchiveVersion         = @"1.0.3"; // internal version included when archiving via encodeWithCoder
static NSString * const kSFOAuthAccessGroup            = @"com.salesforce.oauth";
static NSString * const kSFOAuthProtocolHttps          = @"https";

NSString * const kSFOAuthServiceAccess          = @"com.salesforce.mobilesdk.oauth.access";
NSString * const kSFOAuthServiceRefresh         = @"com.salesforce.mobilesdk.oauth.refresh";
NSString * const kSFOAuthServiceLightningSid    = @"com.salesforce.mobilesdk.oauth.lightningSid";
NSString * const kSFOAuthServiceVfSid           = @"com.salesforce.mobilesdk.oauth.vfSid";
NSString * const kSFOAuthServiceContentSid      = @"com.salesforce.mobilesdk.oauth.contentSid";
NSString * const kSFOAuthServiceCsrf            = @"com.salesforce.mobilesdk.oauth.csrf";
NSString * const kSFOAuthServiceParentSid       = @"com.salesforce.mobilesdk.oauth.parentSid";
NSString * const kSFOAuthServiceUiSid           = @"com.salesforce.mobilesdk.oauth.uiSid";
NSString * const kSFOAuthServiceBeaconChildConsumerKey    = @"com.salesforce.mobilesdk.oauth.beaconChildConsumerKey";
NSString * const kSFOAuthServiceBeaconChildConsumerSecret = @"com.salesforce.mobilesdk.oauth.beaconChildConsumerSecret";

NSString * const kSFOAuthServiceLegacyAccess    = @"com.salesforce.oauth.access";
NSString * const kSFOAuthServiceLegacyRefresh   = @"com.salesforce.oauth.refresh";

static NSString * const kSFOAuthDefaultDomain          = @"login.salesforce.com";
static NSString * const kSFOAuthClusterImplementationKey = @"SFOAuthClusterImplementation";

NSException * SFOAuthInvalidIdentifierException(void) {
    return [[NSException alloc] initWithName:NSInternalInconsistencyException
                                      reason:@"identifier cannot be nil or empty"
                                    userInfo:nil];
}

@implementation SFOAuthCredentials

@synthesize identifier                = _identifier;
@synthesize domain                    = _domain;
@synthesize clientId                  = _clientId;
@synthesize redirectUri               = _redirectUri;
@synthesize organizationId            = _organizationId; // cached org ID derived from identityURL
@synthesize identityUrl               = _identityUrl;
@synthesize userId                    = _userId;         // cached user ID derived from identityURL
@synthesize instanceUrl               = _instanceUrl;
@synthesize apiInstanceUrl            = _apiInstanceUrl;
@synthesize scopes                    = _scopes;
@synthesize issuedAt                  = _issuedAt;
@synthesize lastTokenRotationDate     = _lastTokenRotationDate;
@synthesize protocol                  = _protocol;
@synthesize encrypted                 = _encrypted;
@synthesize additionalOAuthFields     = _additionalOAuthFields;
@synthesize jwt                       = _jwt;

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (id)initWithCoder:(NSCoder *)coder {
    NSString *clusterClassName = [coder decodeObjectOfClass:[NSString class] forKey:kSFOAuthClusterImplementationKey];
    _credentialsChangeSet = [NSMutableDictionary new];
    if (clusterClassName.length == 0) {
        // Legacy credentials class (which doesn't have a persisted implementation class)
        // should default to SFOAuthKeychainCredentials.
        clusterClassName = @"SFOAuthKeychainCredentials";
    }
    Class clusterClass = NSClassFromString(clusterClassName) ?: self.class;
    if ([self isMemberOfClass:clusterClass]) {
        self = [super init];
        if (self) {
            self.identifier     = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthIdentifier"];
            self.domain         = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthDomain"];
            self.clientId       = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthClientId"];
            self.redirectUri    = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthRedirectUri"];
            self.organizationId = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthOrganizationId"];
            self.identityUrl    = [coder decodeObjectOfClass:[NSURL class]    forKey:@"SFOAuthIdentityUrl"];
            self.instanceUrl    = [coder decodeObjectOfClass:[NSURL class]    forKey:@"SFOAuthInstanceUrl"];
            self.apiInstanceUrl = [coder decodeObjectOfClass:[NSURL class]    forKey:@"SFOAuthApiInstanceUrl"];
            self.scopes         = [coder decodeObjectOfClasses:[NSSet setWithObjects:[NSArray class], [NSString class], nil] forKey:@"SFOAuthScopes"];
            self.communityId    = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthCommunityId"];
            self.communityUrl   = [coder decodeObjectOfClass:[NSURL class]    forKey:@"SFOAuthCommunityUrl"];
            self.issuedAt       = [coder decodeObjectOfClass:[NSDate class]   forKey:@"SFOAuthIssuedAt"];
            self.lastTokenRotationDate = [coder decodeObjectOfClass:[NSDate class] forKey:@"SFOAuthLastTokenRotationDate"];
            self.additionalOAuthFields = [coder decodeObjectOfClasses:[NSSet setWithObjects:[NSDictionary class], [NSString class], nil] forKey:@"SFOAuthAdditionalFields"];
            NSString *protocolVal = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthProtocol"];
            if (nil != protocolVal) {
                self.protocol = protocolVal;
            } else {
                self.protocol = kSFOAuthProtocolHttps;
            }
            NSNumber *encryptedBool = [coder decodeObjectOfClass:[NSNumber class] forKey:@"SFOAuthEncrypted"];
            _encrypted = (encryptedBool
                          ? [encryptedBool boolValue]
                          : [coder decodeBoolForKey:@"SFOAuthEncrypted"]);

            self.lightningDomain  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthLightningDomain"];
            self.vfDomain  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthVFDomain"];
            self.contentDomain = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthContentDomain"];
            self.cookieClientSrc  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthClientSrc"];
            self.cookieSidClient  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthCookieSidClient"];
            self.sidCookieName  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthSidCookieName"];
            self.tokenFormat  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthTokenFormat"];
            self.tokenType  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthTokenType"];

            if ([self isMemberOfClass:[SFOAuthCredentials class]]) {
                // Otherwise they are stored in keychain
                self.refreshToken = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthRefreshToken"];
                self.accessToken  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthAccessToken"];
                self.lightningSid  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthLightningSID"];
                self.vfSid  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthVFSID"];
                self.contentSid  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthContentSID"];
                self.csrfToken  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthCSRFToken"];
                self.parentSid = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthParentSID"];
                self.beaconChildConsumerKey  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthBeaconChildConsumerKey"];
                self.beaconChildConsumerSecret  = [coder decodeObjectOfClass:[NSString class] forKey:@"SFOAuthBeaconChildConsumerSecret"];
            }
        }
    } else {
        self = [[clusterClass alloc] initWithCoder:coder];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:NSStringFromClass(self.class) forKey:kSFOAuthClusterImplementationKey];
    [coder encodeObject:self.identifier         forKey:@"SFOAuthIdentifier"];
    [coder encodeObject:self.domain             forKey:@"SFOAuthDomain"];
    [coder encodeObject:self.clientId           forKey:@"SFOAuthClientId"];
    [coder encodeObject:self.redirectUri        forKey:@"SFOAuthRedirectUri"];
    [coder encodeObject:self.organizationId     forKey:@"SFOAuthOrganizationId"];
    [coder encodeObject:self.identityUrl        forKey:@"SFOAuthIdentityUrl"];
    [coder encodeObject:self.instanceUrl        forKey:@"SFOAuthInstanceUrl"];
    [coder encodeObject:self.apiInstanceUrl     forKey:@"SFOAuthApiInstanceUrl"];
    [coder encodeObject:self.scopes             forKey:@"SFOAuthScopes"];
    [coder encodeObject:self.communityId        forKey:@"SFOAuthCommunityId"];
    [coder encodeObject:self.communityUrl       forKey:@"SFOAuthCommunityUrl"];
    [coder encodeObject:self.issuedAt           forKey:@"SFOAuthIssuedAt"];
    [coder encodeObject:self.lastTokenRotationDate forKey:@"SFOAuthLastTokenRotationDate"];
    [coder encodeObject:self.protocol           forKey:@"SFOAuthProtocol"];
    [coder encodeObject:self.lightningDomain    forKey:@"SFOAuthLightningDomain"];
    [coder encodeObject:self.vfDomain           forKey:@"SFOAuthVFDomain"];
    [coder encodeObject:self.contentDomain      forKey:@"SFOAuthContentDomain"];
    [coder encodeObject:self.cookieClientSrc    forKey:@"SFOAuthClientSrc"];
    [coder encodeObject:self.cookieSidClient    forKey:@"SFOAuthCookieSidClient"];
    [coder encodeObject:self.sidCookieName      forKey:@"SFOAuthSidCookieName"];
    [coder encodeObject:self.tokenFormat        forKey:@"SFOAuthTokenFormat"];
    [coder encodeObject:self.tokenType          forKey:@"SFOAuthTokenType"];
    [coder encodeObject:kSFOAuthArchiveVersion  forKey:@"SFOAuthArchiveVersion"];
    [coder encodeObject:@(self.isEncrypted)     forKey:@"SFOAuthEncrypted"];
    [coder encodeObject:self.additionalOAuthFields forKey:@"SFOAuthAdditionalFields"];
}

- (instancetype)initWithIdentifier:(NSString *)theIdentifier clientId:(NSString*)theClientId encrypted:(BOOL)encrypted {
    return [self initWithIdentifier:theIdentifier clientId:theClientId encrypted:encrypted storageType:SFOAuthCredentialsStorageTypeKeychain];
}

- (instancetype)initWithIdentifier:(NSString *)theIdentifier clientId:(NSString *)theClientId encrypted:(BOOL)encrypted storageType:(SFOAuthCredentialsStorageType)type {
    Class targetClass;
    switch (type) {
        case SFOAuthCredentialsStorageTypeNone:
            targetClass = NSClassFromString(@"SFOAuthCredentials");
            break;
        case SFOAuthCredentialsStorageTypeKeychain:
        default:
            targetClass = NSClassFromString(@"SFOAuthKeychainCredentials");
            break;
    }
    if ([self isMemberOfClass:targetClass]) {
        self = [super init];
        if (self) {
            self.identifier           = theIdentifier;
            self.clientId             = theClientId;
            self.domain               = kSFOAuthDefaultDomain;
            self.protocol             = kSFOAuthProtocolHttps;
            _encrypted                = encrypted;
        }
    } else {
        self = [[targetClass alloc] initWithIdentifier:theIdentifier clientId:theClientId encrypted:encrypted storageType:type];
    }
    _credentialsChangeSet = [NSMutableDictionary new];
    return self;
}

#pragma mark - NSCopying

- (id)copyWithZone:(nullable NSZone *)zone {
    SFOAuthCredentials *copyCreds = [[[self class] allocWithZone:zone] initWithIdentifier:self.identifier clientId:self.clientId encrypted:self.encrypted];
    [copyCreds copyFieldsFromCredentials:self];
    return copyCreds;
}

- (void)copyFieldsFromCredentials:(SFOAuthCredentials *)other {
    self.protocol = other.protocol;
    self.domain = other.domain;
    self.redirectUri = other.redirectUri;
    self.jwt = other.jwt;
    self.refreshToken = other.refreshToken;
    self.accessToken = other.accessToken;
    self.instanceUrl = other.instanceUrl;
    self.apiInstanceUrl = other.apiInstanceUrl;
    self.scopes = other.scopes;
    self.communityId = other.communityId;
    self.communityUrl = other.communityUrl;
    self.issuedAt = other.issuedAt;
    self.lastTokenRotationDate = other.lastTokenRotationDate;

    // NB: Intentionally ordering the copying of these, because setting the identity URL automatically
    // sets the OrgID and UserID.  This ensures the values stay in sync.
    self.identityUrl = other.identityUrl;
    self.organizationId = other.organizationId;
    self.userId = other.userId;
    self.lightningDomain = other.lightningDomain;
    self.lightningSid = other.lightningSid;
    self.vfDomain = other.vfDomain;
    self.vfSid = other.vfSid;
    self.contentDomain = other.contentDomain;
    self.contentSid = other.contentSid;
    self.csrfToken = other.csrfToken;
    self.cookieClientSrc = other.cookieClientSrc;
    self.cookieSidClient = other.cookieSidClient;
    self.sidCookieName = other.sidCookieName;
    self.parentSid = other.parentSid;
    self.uiSid = other.uiSid;
    self.tokenFormat = other.tokenFormat;
    self.tokenType = other.tokenType;
    self.beaconChildConsumerKey = other.beaconChildConsumerKey;
    self.beaconChildConsumerSecret = other.beaconChildConsumerSecret;
    self.additionalOAuthFields = [other.additionalOAuthFields copy];
}

- (void)mergeCredentialsFromCredentials:(SFOAuthCredentials *)other {
    if (other == nil || other == self) {
        return;
    }
    [self copyFieldsFromCredentials:other];

    // copyFieldsFromCredentials: uses the property setters, which (unlike -updateCredentials:) do not
    // record into credentialsChangeSet. `other` is the instance the shared token refresher ran
    // -updateCredentials: on, so its change set holds exactly the fields this refresh altered. Carry
    // those entries over so a coalesced, coordinator-driven refresh still drives the
    // SFUserAccountDataChange notification that -[SFUserAccountManager applyCredentials:] posts from
    // the change set (e.g. access-token rotation); without this the change set would be empty and the
    // notification would be skipped. Snapshot under other's lock, then apply under ours, to avoid
    // holding both locks at once.
    NSDictionary *otherChanges;
    @synchronized (other->_credentialsChangeSet) {
        otherChanges = [other->_credentialsChangeSet copy];
    }
    @synchronized (_credentialsChangeSet) {
        [_credentialsChangeSet addEntriesFromDictionary:otherChanges];
    }
}

#pragma mark - Public Methods

- (NSString *)clientId {
    @synchronized(self) {
        return [_clientId copy];
    }
}

- (NSURL *)apiUrl {
    if (nil != self.communityUrl) {
        return self.communityUrl;
    }
    return self.instanceUrl;
}

/*
 TEMPORARY REVIEW WALKTHROUGH: Invalidate checks before changing the Salesforce
 authentication host
 domain is the host used to start Salesforce authentication and receive App
 Attestation challenge/key requests. @synchronized(self) prevents a mixed read
 of old and new fields. A changed host invalidates the old
 AppAttestationRequestValidity before assignment, while retaining saved Apple-
 key progress.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Sets the Salesforce authentication host, invalidating App Attestation
/// checks for these credentials if the host changes.
///
/// - Parameter domain: Salesforce authentication host to assign to these OAuth
/// credentials.
- (void)setDomain:(NSString *)domain {
    @synchronized(self) {
        if (_domain != domain && ![_domain isEqualToString:domain]) {
            // Invalidate App Attestation before changing the Salesforce
            // authentication host.
            [SFSDKAppAttestation invalidateAppAttestationCredentialChecks:self];
            _domain = [domain copy];
        }
    }
}

- (void)setClientId:(NSString *)theClientId {
    @synchronized(self) {
        /*
         TEMPORARY REVIEW WALKTHROUGH: Invalidate checks before changing the
         configured Salesforce OAuth client ID
         clientId is the consumer key identifying the configured Salesforce
         External Client App or legacy Connected App. We invalidate the old
         AppAttestationRequestValidity before changing it. This value is sent
         as consumerKey to Salesforce App Attestation endpoints; it is not the
         Apple key identifier.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        if (theClientId != _clientId && ![theClientId isEqualToString:_clientId]) {
            // Invalidate App Attestation before changing the Salesforce OAuth
            // client ID.
            [SFSDKAppAttestation invalidateAppAttestationCredentialChecks:self];
            _clientId = [theClientId copy];
        }
    }
}

- (NSString *)identifier {
    @synchronized(self) {
        return [_identifier copy];
    }
}

- (void)setIdentifier:(NSString *)theIdentifier {
    @synchronized(self) {
        /*
         TEMPORARY REVIEW WALKTHROUGH: Invalidate checks before changing the
         Mobile SDK identifier for these credentials
         identifier distinguishes this set of Mobile SDK OAuth credentials and
         its Keychain entries when stored. Changing it invalidates the old
         AppAttestationRequestValidity before copying the exact new text. It is
         distinct from the Salesforce OAuth client ID and Apple key identifier.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        if (theIdentifier != _identifier && ![theIdentifier isEqualToString:_identifier]) {
            // Invalidate App Attestation before changing the Mobile SDK
            // credential identifier.
            [SFSDKAppAttestation invalidateAppAttestationCredentialChecks:self];
            _identifier = [theIdentifier copy];
        }
    }
}

// This setter is exposed publicly for unit tests.
- (void)setIdentityUrl:(NSURL *)identityUrl {
    if (![identityUrl isEqual:_identityUrl]) {
        _identityUrl = [identityUrl copy];
        _userId = nil;
        _organizationId = nil;
        if (_identityUrl.path) {
            NSArray *pathComps = [_identityUrl.path componentsSeparatedByString:@"/"];
            if (pathComps.count < 2) {
                [SFSDKCoreLogger d:[self class] format:@"%@:setIdentityUrl: invalid identityUrl: %@", [self class], _identityUrl];
                return;
            }
            self.userId = pathComps[pathComps.count - 1];
            self.organizationId = pathComps[pathComps.count - 2];
        } else {
            [SFSDKCoreLogger d:[self class] format:@"%@:setIdentityUrl: invalid or nil identityUrl: %@", [self class], _identityUrl];
        }
    }
}

// This setter is exposed publicly for unit tests.
- (void)setUserId:(NSString *)userId {
    if (userId && ![userId isEqualToString:_userId]) {
        _userId = [userId copy];
    }
}

- (NSString *)description {
    NSString *format = @"<%@: %p, identifier=\"%@\" clientId=\"%@\" domain=\"%@\" identityUrl=\"%@\" instanceUrl=\"%@\" apiInstanceUrl=\"%@\" "
                       @"communityId=\"%@\" communityUrl=\"%@\" scopes=\"%@\" "
                       @"issuedAt=\"%@\" organizationId=\"%@\" protocol=\"%@\" redirectUri=\"%@\">";
    return [NSString stringWithFormat:format, NSStringFromClass(self.class), self,
            self.identifier, self.clientId, self.domain, self.identityUrl, self.instanceUrl, self.apiInstanceUrl,
            self.communityId, self.communityUrl, self.scopes,
            self.issuedAt, self.organizationId, self.protocol, self.redirectUri];
}

- (void)revoke {
    [self revokeAccessToken];
    [self revokeRefreshToken];
}

- (void)revokeAccessToken {
    if (!([self.identifier length] > 0)) @throw SFOAuthInvalidIdentifierException();
    [SFSDKCoreLogger d:[self class] format:@"%@:revokeAccessToken: access token revoked", [self class]];
    self.accessToken = nil;
}

- (void)revokeRefreshToken {
    if (!([self.identifier length] > 0)) @throw SFOAuthInvalidIdentifierException();
    [SFSDKCoreLogger d:[self class] format:@"%@:revokeRefreshToken: refresh token revoked. Cleared identityUrl, instanceUrl, issuedAt fields", [self class]];
    self.refreshToken = nil;
    self.instanceUrl  = nil;
    self.apiInstanceUrl = nil;
    self.scopes       = nil;
    self.communityId  = nil;
    self.communityUrl = nil;
    self.issuedAt     = nil;
    self.identityUrl  = nil;
    self.lightningDomain = nil;
    self.lightningSid = nil;
    self.vfDomain = nil;
    self.vfSid = nil;
    self.contentDomain = nil;
    self.contentSid = nil;
    self.csrfToken = nil;
    self.cookieClientSrc = nil;
    self.cookieSidClient = nil;
    self.sidCookieName = nil;
    self.parentSid = nil;
    self.uiSid = nil;
    self.tokenFormat = nil;
    self.tokenType = nil;
    self.beaconChildConsumerKey = nil;
    self.beaconChildConsumerSecret = nil;
}

- (void)setPropertyForKey:(NSString *) propertyName withValue:(id) newValue {
    id oldValue = [self valueForKey:propertyName];
    if (newValue) {
        if (![newValue isEqual:oldValue]) {
            @synchronized (_credentialsChangeSet) {
                _credentialsChangeSet[propertyName] = @[oldValue == nil ? [NSNull null] : oldValue, newValue];
            }
        }
    }
    [self setValue:newValue forKey:propertyName];
}

- (void)resetCredentialsChangeSet {
    if (_credentialsChangeSet) {
        @synchronized (_credentialsChangeSet) {
            [_credentialsChangeSet removeAllObjects];
        }
    }
}

- (BOOL)hasPropertyValueChangedForKey:(NSString *) key {
    return [_credentialsChangeSet objectForKey:key] != nil;
}

- (NSURL *)overrideDomainIfNeeded {
    // Precedence: communityUrl > instanceUrl > domain. instanceUrl is populated only after the first
    // token response, so a nil instanceUrl naturally identifies the code-exchange path.
    if (self.communityId && self.communityUrl) {
        return self.communityUrl;
    }

    if (self.instanceUrl) {
        return self.instanceUrl;
    }

    NSString *protocolHost = [NSString stringWithFormat:@"%@://%@", self.protocol, self.domain];
    return [NSURL URLWithString:protocolHost];
}

/** Update the credentials using the provided oauth parameters.
 This method only update the following parameters:
 - accessToken
 - issuedAt
 - instanceUrl
 - apiInstanceUrl
 - scopes
 - identityUrl
 - communityId
 - communityUrl
 - refreshToken
 - lightningDomain
 - lightningSid
 - vfDomain
 - vfSid
 - contentDomain
 - contentSid
 - csrfToken
 - cookieClientSrc
 - cookieSidClient
 - sidCookieName
 - parentSid
 - tokenFormat
 - beaconChildConsumerKey
 - beaconChildConsumerSecret
 */
- (void)updateCredentials:(NSDictionary *) params {
    if (params[kSFOAuthAccessToken]) {
        [self setPropertyForKey:@"accessToken" withValue:params[kSFOAuthAccessToken]];
    }
    if (params[kSFOAuthIssuedAt]) {
        self.issuedAt = [SFSDKOAuth2 timestampStringToDate:params[kSFOAuthIssuedAt]];
    }
    if (params[kSFOAuthInstanceUrl]) {
        [self setPropertyForKey:@"instanceUrl" withValue:[NSURL URLWithString:params[kSFOAuthInstanceUrl]]];
    }
    if (params[kSFOAuthApiInstanceUrl]) {
        [self setPropertyForKey:@"apiInstanceUrl" withValue:[NSURL URLWithString:params[kSFOAuthApiInstanceUrl]]];
    }
    if (params[kSFOAuthScope]) {
        NSString *rawScope = params[kSFOAuthScope];
        NSArray<NSString *> *scopesArray = [rawScope componentsSeparatedByString:@" "];
        [self setPropertyForKey:@"scopes" withValue:scopesArray];
    }
    if (params[kSFOAuthId]) {
        [self setPropertyForKey:@"identityUrl" withValue:[NSURL URLWithString:params[kSFOAuthId]]];
    }
    if (params[kSFOAuthCommunityId]) {
        [self setPropertyForKey:@"communityId" withValue:params[kSFOAuthCommunityId]];
    }
    if (params[kSFOAuthCommunityUrl]) {
        [self setPropertyForKey:@"communityUrl" withValue:[NSURL URLWithString:params[kSFOAuthCommunityUrl]]];
    }
    if (params[kSFOAuthRefreshToken]) {
        [self setPropertyForKey:@"refreshToken" withValue:params[kSFOAuthRefreshToken]];
    }
    if (params[kSFOAuthLightningDomain]) {
        self.lightningDomain = params[kSFOAuthLightningDomain];
    }
    if (params[kSFOAuthLightningSID]) {
        self.lightningSid = params[kSFOAuthLightningSID];
    }
    if (params[kSFOAuthVFDomain]) {
        self.vfDomain = params[kSFOAuthVFDomain];
    }
    if (params[kSFOAuthVFSID]) {
        self.vfSid = params[kSFOAuthVFSID];
    }
    if (params[kSFOAuthContentDomain]) {
        self.contentDomain = params[kSFOAuthContentDomain];
    }
    if (params[kSFOAuthContentSID]) {
        self.contentSid = params[kSFOAuthContentSID];
    }
    if (params[kSFOAuthCSRFToken]) {
        self.csrfToken = params[kSFOAuthCSRFToken];
    }
    if (params[kSFOAuthCookieClientSrc]) {
        self.cookieClientSrc = params[kSFOAuthCookieClientSrc];
    }
    if (params[kSFOAuthCookieSidClient]) {
        self.cookieSidClient = params[kSFOAuthCookieSidClient];
    }
    if (params[kSFOAuthSidCookieName]) {
        self.sidCookieName = params[kSFOAuthSidCookieName];
    }
    if (params[kSFOAuthParentSid]) {
        self.parentSid = params[kSFOAuthParentSid];
    }
    // Clear uiSid when the token type is known and non-DPoP so a stale DPoP
    // uiSid is not left behind after a DPoP-to-Bearer downgrade.
    if (params[kSFOAuthTokenType]) {
        self.uiSid = [kSFOAuthDPoPTokenType isEqualToString:params[kSFOAuthTokenType]] ? params[kSFOAuthUiSid] : nil;
    }
    if (params[kSFOAuthTokenFormat]) {
        self.tokenFormat = params[kSFOAuthTokenFormat];
    }
    if (params[kSFOAuthTokenType]) {
        self.tokenType = params[kSFOAuthTokenType];
    }
    // TODO: Remove kSFOAuthLegacyBeaconChildConsumer* fallback once server version 264 has rolled out everywhere.
    if (params[kSFOAuthBeaconChildConsumerKey]) {
        self.beaconChildConsumerKey = params[kSFOAuthBeaconChildConsumerKey];
    } else if (params[kSFOAuthLegacyBeaconChildConsumerKey]) {
        self.beaconChildConsumerKey = params[kSFOAuthLegacyBeaconChildConsumerKey];
    }
    if (params[kSFOAuthBeaconChildConsumerSecret]) {
        self.beaconChildConsumerSecret = params[kSFOAuthBeaconChildConsumerSecret];
    } else if (params[kSFOAuthLegacyBeaconChildConsumerSecret]) {
        self.beaconChildConsumerSecret = params[kSFOAuthLegacyBeaconChildConsumerSecret];
    }
}

- (NSString*)getClientIdForRefresh {
    return self.beaconChildConsumerKey.length != 0 ? self.beaconChildConsumerKey : self.clientId;
}

- (NSString *)mainSid {
    if (self.uiSid) { return self.uiSid; }
    return [@"jwt" isEqualToString:self.tokenFormat] ? self.parentSid : self.accessToken;
}

@end
