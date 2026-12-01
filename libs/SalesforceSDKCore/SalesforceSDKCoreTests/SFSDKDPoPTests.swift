//
//  SFSDKDPoPTests.swift
//  SalesforceSDKCore
//
//  Copyright (c) 2026-present, salesforce.com, inc. All rights reserved.
//
//  Redistribution and use of this software in source and binary forms, with or without modification,
//  are permitted provided that the following conditions are met:
//  * Redistributions of source code must retain the above copyright notice, this list of conditions
//  and the following disclaimer.
//  * Redistributions in binary form must reproduce the above copyright notice, this list of
//  conditions and the following disclaimer in the documentation and/or other materials provided
//  with the distribution.
//  * Neither the name of salesforce.com, inc. nor the names of its contributors may be used to
//  endorse or promote products derived from this software without specific prior written
//  permission of salesforce.com, inc.
//
//  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR
//  IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
//  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
//  CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
//  DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
//  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
//  WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY
//  WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

import Foundation
import Security
import XCTest
@testable import SalesforceSDKCore

class SFSDKDPoPTests: XCTestCase {

    private let testScope = "test-credentials-id-\(UUID().uuidString)"
    private let tokenURL = URL(string: "https://login.salesforce.com/services/oauth2/token")!

    override func setUpWithError() throws {
        try super.setUpWithError()
        DPoPKeyStore.shared.delete(forScope: testScope)
        DPoPNonceCache.shared.clear(forScope: testScope)
    }

    override func tearDownWithError() throws {
        DPoPKeyStore.shared.delete(forScope: testScope)
        DPoPNonceCache.shared.clear(forScope: testScope)
        try super.tearDownWithError()
    }

    // MARK: - Proof builder

    func test_givenValidKeyPair_whenBuildProof_thenJwsHasThreeSegmentsAndValidHeader() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let proof = try DPoPProofBuilder.buildProof(httpMethod: "POST",
                                                         htu: tokenURL,
                                                         nonce: nil,
                                                         keyPair: pair,
                                                         now: Date(timeIntervalSince1970: 1_700_000_000))
        let segments = proof.split(separator: ".")
        XCTAssertEqual(segments.count, 3)
        let header = try decodeBase64UrlJSON(String(segments[0]))
        XCTAssertEqual(header["typ"] as? String, "dpop+jwt")
        XCTAssertEqual(header["alg"] as? String, "ES256")
        let jwk = try XCTUnwrap(header["jwk"] as? [String: Any])
        XCTAssertEqual(jwk["kty"] as? String, "EC")
        XCTAssertEqual(jwk["crv"] as? String, "P-256")
        XCTAssertNotNil(jwk["x"] as? String)
        XCTAssertNotNil(jwk["y"] as? String)
    }

    func test_givenNonceProvided_whenBuildProof_thenPayloadIncludesNonce() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let proof = try DPoPProofBuilder.buildProof(httpMethod: "POST",
                                                         htu: tokenURL,
                                                         nonce: "abc123",
                                                         keyPair: pair)
        let segments = proof.split(separator: ".")
        let payload = try decodeBase64UrlJSON(String(segments[1]))
        XCTAssertEqual(payload["nonce"] as? String, "abc123")
        XCTAssertEqual(payload["htm"] as? String, "POST")
        XCTAssertEqual(payload["htu"] as? String, tokenURL.absoluteString)
        XCTAssertNotNil(payload["jti"] as? String)
        XCTAssertNotNil(payload["iat"] as? Int)
    }

    func test_givenURLWithQueryAndFragment_whenBuildProof_thenHtuIsCanonicalized() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let messy = URL(string: "https://login.salesforce.com/services/oauth2/token?foo=bar#frag")!
        let proof = try DPoPProofBuilder.buildProof(httpMethod: "POST",
                                                         htu: messy,
                                                         nonce: nil,
                                                         keyPair: pair)
        let segments = proof.split(separator: ".")
        let payload = try decodeBase64UrlJSON(String(segments[1]))
        XCTAssertEqual(payload["htu"] as? String, "https://login.salesforce.com/services/oauth2/token")
    }

    func test_givenAccessTokenProvided_whenBuildProof_thenPayloadIncludesAth() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let accessToken = "00DXX0000000000!ARQAQGyAccessTokenLiteralValue"
        let proof = try DPoPProofBuilder.buildProof(httpMethod: "GET",
                                                    htu: URL(string: "https://example.salesforce.com/services/data/v60.0/sobjects/Account")!,
                                                    nonce: nil,
                                                    accessToken: accessToken,
                                                    keyPair: pair)
        let payload = try decodeBase64UrlJSON(String(proof.split(separator: ".")[1]))
        let ath = try XCTUnwrap(payload["ath"] as? String)

        // ath = base64url(SHA-256(access_token)) per RFC 9449 §4.2.
        let expected = (((accessToken.data(using: .utf8)! as NSData)
                            .sfsdk_sha256()!) as NSData).sfsdk_base64UrlString()
        XCTAssertEqual(ath, expected)
    }

    func test_givenNoAccessToken_whenBuildProof_thenPayloadOmitsAth() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let proof = try DPoPProofBuilder.buildProof(httpMethod: "POST",
                                                    htu: tokenURL,
                                                    nonce: nil,
                                                    keyPair: pair)
        let payload = try decodeBase64UrlJSON(String(proof.split(separator: ".")[1]))
        XCTAssertNil(payload["ath"], "Token-endpoint proofs must not include ath")
    }

    func test_givenEmptyAccessToken_whenBuildProof_thenPayloadOmitsAth() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let proof = try DPoPProofBuilder.buildProof(httpMethod: "GET",
                                                    htu: tokenURL,
                                                    nonce: nil,
                                                    accessToken: "",
                                                    keyPair: pair)
        let payload = try decodeBase64UrlJSON(String(proof.split(separator: ".")[1]))
        XCTAssertNil(payload["ath"])
    }

    func test_givenSamePair_whenBuildProofTwice_thenJtisDiffer() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let p1 = try DPoPProofBuilder.buildProof(httpMethod: "POST", htu: tokenURL, nonce: nil, keyPair: pair)
        let p2 = try DPoPProofBuilder.buildProof(httpMethod: "POST", htu: tokenURL, nonce: nil, keyPair: pair)
        let jti1 = try decodeBase64UrlJSON(String(p1.split(separator: ".")[1]))["jti"] as? String
        let jti2 = try decodeBase64UrlJSON(String(p2.split(separator: ".")[1]))["jti"] as? String
        XCTAssertNotNil(jti1)
        XCTAssertNotNil(jti2)
        XCTAssertNotEqual(jti1, jti2)
    }

    func test_givenProof_whenSignatureIsVerified_thenItValidatesAgainstPublicKey() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let proof = try DPoPProofBuilder.buildProof(httpMethod: "POST", htu: tokenURL, nonce: nil, keyPair: pair)
        let segments = proof.split(separator: ".")
        let signingInput = "\(segments[0]).\(segments[1])"
        let inputData = signingInput.data(using: .utf8)!
        let rawSig = try base64UrlDecode(String(segments[2]))
        XCTAssertEqual(rawSig.count, 64)
        let derSig = try derEncodeRawECSignature(rawSig)
        var error: Unmanaged<CFError>?
        let ok = SecKeyVerifySignature(pair.publicKey,
                                       .ecdsaSignatureMessageX962SHA256,
                                       inputData as CFData,
                                       derSig as CFData,
                                       &error)
        XCTAssertTrue(ok, "Signature should verify against public key. error=\(String(describing: error))")
    }

    // MARK: - JWK thumbprint (RFC 7638)

    /// Precomputed RFC 7638 thumbprint for a fixed P-256 public key.
    /// The point (X, Y) is drawn from RFC 6979 §A.2.5. The expected thumbprint
    /// is computed offline as `base64url(SHA-256(canonical_json({crv:"P-256",
    /// kty:"EC", x:<...>, y:<...>})))` where the canonical JSON has sorted keys,
    /// UTF-8 encoding, and no whitespace. Any drift in canonicalization
    /// (unsorted keys, added whitespace, wrong base64 flavor, or a bad SHA-256)
    /// will make this fixture fail.
    func test_givenFixedTestKeyPair_whenJwkThumbprint_thenMatchesPrecomputedRFC7638Value() throws {
        let publicKey = try Self.makeTestPublicKey()
        let thumbprint = try DPoPProofBuilder.jwkThumbprint(publicKey: publicKey)
        XCTAssertEqual(thumbprint, Self.expectedThumbprintForTestKey)
    }

    /// Result must be a 43-character base64url string with no padding.
    func test_givenFixedTestKeyPair_whenJwkThumbprint_thenMatchesBase64UrlShape() throws {
        let publicKey = try Self.makeTestPublicKey()
        let thumbprint = try DPoPProofBuilder.jwkThumbprint(publicKey: publicKey)
        XCTAssertEqual(thumbprint.count, 43)
        let pattern = try NSRegularExpression(pattern: "^[A-Za-z0-9_-]{43}$")
        let range = NSRange(location: 0, length: thumbprint.utf16.count)
        XCTAssertNotNil(pattern.firstMatch(in: thumbprint, options: [], range: range),
                        "thumbprint must be a 43-char base64url string")
    }

    /// Two independent key pairs must produce different thumbprints — sanity
    /// that the helper is actually reading key material, not returning a constant.
    func test_givenTwoIndependentKeyPairs_whenJwkThumbprint_thenValuesDiffer() throws {
        let scopeA = "thumbprint-a-\(UUID().uuidString)"
        let scopeB = "thumbprint-b-\(UUID().uuidString)"
        defer {
            DPoPKeyStore.shared.delete(forScope: scopeA)
            DPoPKeyStore.shared.delete(forScope: scopeB)
        }
        let pairA = try DPoPKeyStore.shared.keyPair(forScope: scopeA)
        let pairB = try DPoPKeyStore.shared.keyPair(forScope: scopeB)
        let thumbA = try DPoPProofBuilder.jwkThumbprint(publicKey: pairA.publicKey)
        let thumbB = try DPoPProofBuilder.jwkThumbprint(publicKey: pairB.publicKey)
        XCTAssertNotEqual(thumbA, thumbB)
        XCTAssertEqual(thumbA.count, 43)
        XCTAssertEqual(thumbB.count, 43)
    }

    /// The thumbprint of a key pair equals the RFC 7638
    /// thumbprint recomputed from the `jwk` claim of a DPoP proof built with
    /// the same key pair. This is the invariant that binds `/authorize` to
    /// `/token`: whatever thumbprint the SDK sends in `dpop_jkt`, the server
    /// will later independently compute from the proof's `jwk` claim and
    /// compare byte-for-byte.
    func test_givenSameKeyPair_whenJwkThumbprintAndProofJwkRehashed_thenValuesMatch() throws {
        let pair = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let thumbprint = try DPoPProofBuilder.jwkThumbprint(publicKey: pair.publicKey)

        let proof = try DPoPProofBuilder.buildProof(httpMethod: "POST",
                                                    htu: tokenURL,
                                                    nonce: nil,
                                                    keyPair: pair)
        let segments = proof.split(separator: ".")
        let header = try decodeBase64UrlJSON(String(segments[0]))
        let jwk = try XCTUnwrap(header["jwk"] as? [String: String])

        // Recompute the thumbprint from the proof's jwk claim using the same
        // RFC 7638 canonicalization (sorted keys, no whitespace, UTF-8).
        let canonicalData = try JSONSerialization.data(withJSONObject: jwk,
                                                       options: [.sortedKeys, .withoutEscapingSlashes])
        let digest = try XCTUnwrap((canonicalData as NSData).sfsdk_sha256())
        let recomputed = (digest as NSData).sfsdk_base64UrlString()
        XCTAssertEqual(thumbprint, recomputed,
                       "dpop_jkt (authorize) must equal RFC 7638 thumbprint of jwk (token proof)")
    }

    // MARK: - Key store

    func test_givenSameScope_whenKeyPairCalledTwice_thenSameKeyIsReturned() throws {
        let p1 = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let p2 = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        // The SecKey backing the same keychain entry should sign identically; sign+compare.
        let payload = "hello".data(using: .utf8)!
        let s1 = try Encryptor.signES256(payload, with: p1.privateKey)
        XCTAssertEqual(s1.count, 64)
        // verify with p2's public key (must be the same pair)
        let der = try derEncodeRawECSignature(s1)
        var error: Unmanaged<CFError>?
        let ok = SecKeyVerifySignature(p2.publicKey,
                                       .ecdsaSignatureMessageX962SHA256,
                                       payload as CFData,
                                       der as CFData,
                                       &error)
        XCTAssertTrue(ok)
    }

    func test_givenEmptyScope_whenKeyPairRequested_thenThrowsMissingScopeIdentifier() {
        XCTAssertThrowsError(try DPoPKeyStore.shared.keyPair(forScope: "")) { error in
            XCTAssertEqual(error as? DPoPKeyStoreError, .missingScopeIdentifier)
        }
    }

    func test_givenPredicateSignals_whenShouldAttachDPoP_thenTokenTypeOrKeyMaterialTriggers() throws {
        // Empty scope always false — never mistake a missing identifier for a DPoP credential.
        XCTAssertFalse(DPoPRequestDecorator.shouldAttachDPoP(scope: "", tokenType: "DPoP"))

        // No token type, no key pair on this scope: predicate false.
        XCTAssertFalse(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: nil))
        XCTAssertFalse(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: "Bearer"))

        // Token type "DPoP" alone (before key pair minted) short-circuits to true.
        XCTAssertTrue(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: "DPoP"))

        // Mint the key pair. Key material is the fallback signal only when tokenType is nil.
        _ = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        XCTAssertTrue(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: nil))
        // An explicit "Bearer" tokenType takes priority — no proof, even with key material present.
        XCTAssertFalse(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: "Bearer"))
        XCTAssertTrue(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: "DPoP"))

        // Removing the key pair collapses back to the tokenType-only signal.
        DPoPKeyStore.shared.delete(forScope: testScope)
        XCTAssertFalse(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: nil))
        XCTAssertFalse(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: "Bearer"))
        XCTAssertTrue(DPoPRequestDecorator.shouldAttachDPoP(scope: testScope, tokenType: "DPoP"))
    }

    func test_givenTokenTypeVariants_whenIsDPoPTokenType_thenMatchesCaseInsensitivelyAndRejectsNilEmptyBearer() {
        // Canonical and casing variants all resolve to DPoP — token_type is case-insensitive per
        // RFC 6749 §5.1 / RFC 9449 §6.1, so the /authorize gate and the migration guards agree
        // no matter how the server cases the value.
        XCTAssertTrue(DPoPRequestDecorator.isDPoPTokenType("DPoP"))
        XCTAssertTrue(DPoPRequestDecorator.isDPoPTokenType("dpop"))
        XCTAssertTrue(DPoPRequestDecorator.isDPoPTokenType("DPOP"))

        // nil / empty / Bearer are not DPoP. nil and empty especially matter: the predicate must
        // preserve the `isEqualToString:` semantics it replaced (a bare `caseInsensitiveCompare:`
        // on a nil receiver would return NSOrderedSame and wrongly read as DPoP).
        XCTAssertFalse(DPoPRequestDecorator.isDPoPTokenType(nil))
        XCTAssertFalse(DPoPRequestDecorator.isDPoPTokenType(""))
        XCTAssertFalse(DPoPRequestDecorator.isDPoPTokenType("Bearer"))
        XCTAssertFalse(DPoPRequestDecorator.isDPoPTokenType("bearer"))
    }

    func test_givenLowercaseDPoPTokenType_whenApplyAuthHeaders_thenStampsDPoPSchemeNotBearer() throws {
        // Regression for W-24027018: server returns lowercase "dpop" in refresh responses
        // (SFOAuthCredentials.m line 492). Case-sensitive == caused applyAuthHeaders to fall
        // through to the Bearer branch on every post-refresh request.
        _ = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let request = NSMutableURLRequest(url: URL(string: "https://test.salesforce.com/services/data/v66.0/sobjects")!)
        try DPoPRequestDecorator.applyAuthHeaders(request, scope: testScope, accessToken: "test_access_token", tokenType: "dpop")
        let auth = request.value(forHTTPHeaderField: "Authorization")
        XCTAssertTrue(auth?.hasPrefix("DPoP ") == true,
                      "lowercase 'dpop' tokenType must produce 'Authorization: DPoP …', got: \(auth ?? "nil")")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "DPoP"),
                        "lowercase 'dpop' tokenType must attach a DPoP proof header")
    }

    func test_givenScope_whenHasKeyPairChecked_thenReflectsKeyMaterialPresenceOnly() throws {
        // Fresh scope: no key material yet.
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: testScope),
                       "hasKeyPair should be false before keyPair(forScope:) is ever called")

        // Minting the pair should flip the flag to true without side-effects on other scopes.
        _ = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        XCTAssertTrue(DPoPKeyStore.shared.hasKeyPair(forScope: testScope),
                      "hasKeyPair should be true after a keypair is minted for the scope")

        // Deletion should flip it back to false.
        DPoPKeyStore.shared.delete(forScope: testScope)
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: testScope),
                       "hasKeyPair should be false after the keypair is deleted")

        // Empty scope must be rejected — never treat "" as a valid credential.
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: ""),
                       "hasKeyPair should be false for an empty scope")
    }

    func test_givenScopedKey_whenDeleted_thenSubsequentLookupGeneratesFreshKey() throws {
        let pair1 = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let payload = "hello".data(using: .utf8)!
        let sig1 = try Encryptor.signES256(payload, with: pair1.privateKey)

        DPoPKeyStore.shared.delete(forScope: testScope)

        let pair2 = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        // pair2's public key should NOT verify signatures from pair1.
        let der = try derEncodeRawECSignature(sig1)
        var error: Unmanaged<CFError>?
        let ok = SecKeyVerifySignature(pair2.publicKey,
                                       .ecdsaSignatureMessageX962SHA256,
                                       payload as CFData,
                                       der as CFData,
                                       &error)
        XCTAssertFalse(ok, "Fresh keypair should not verify signatures from rotated-out key.")
    }

    func test_givenSameScope_whenKeyPairRequestedConcurrently_thenAllReturnTheSameKey() throws {
        let iterations = 50
        var pairs: [DPoPKeyPair?] = Array(repeating: nil, count: iterations)
        let lock = NSLock()

        DispatchQueue.concurrentPerform(iterations: iterations) { i in
            if let pair = try? DPoPKeyStore.shared.keyPair(forScope: testScope) {
                lock.lock()
                pairs[i] = pair
                lock.unlock()
            }
        }

        let resolved = pairs.compactMap { $0 }
        XCTAssertEqual(resolved.count, iterations, "every concurrent caller should get a keypair")

        // All concurrent callers must resolve to the same underlying keychain entry.
        // Verify by signing with one and validating with every other.
        let payload = "concurrent".data(using: .utf8)!
        let sig = try Encryptor.signES256(payload, with: resolved[0].privateKey)
        let der = try derEncodeRawECSignature(sig)
        for pair in resolved {
            var error: Unmanaged<CFError>?
            let ok = SecKeyVerifySignature(pair.publicKey,
                                           .ecdsaSignatureMessageX962SHA256,
                                           payload as CFData,
                                           der as CFData,
                                           &error)
            XCTAssertTrue(ok, "all concurrent callers should yield the same keypair (no double-create)")
        }
    }

    func test_givenDifferentScopes_whenKeyPairRequestedConcurrently_thenEachScopeGetsItsOwnKey() throws {
        let iterations = 20
        let scopes = (0..<iterations).map { "concurrent-scope-\(UUID().uuidString)-\($0)" }
        defer { scopes.forEach { DPoPKeyStore.shared.delete(forScope: $0) } }

        var publicKeys: [SecKey?] = Array(repeating: nil, count: iterations)
        let lock = NSLock()

        DispatchQueue.concurrentPerform(iterations: iterations) { i in
            if let pair = try? DPoPKeyStore.shared.keyPair(forScope: scopes[i]) {
                lock.lock()
                publicKeys[i] = pair.publicKey
                lock.unlock()
            }
        }

        let resolved = publicKeys.compactMap { $0 }
        XCTAssertEqual(resolved.count, iterations)

        // Each per-scope public key should be distinct: a signature from one scope's key
        // must not verify against another scope's public key.
        let payload = "scope-isolation".data(using: .utf8)!
        let firstScopePair = try DPoPKeyStore.shared.keyPair(forScope: scopes[0])
        let sig = try Encryptor.signES256(payload, with: firstScopePair.privateKey)
        let der = try derEncodeRawECSignature(sig)
        for (i, key) in resolved.enumerated() where i != 0 {
            var error: Unmanaged<CFError>?
            let ok = SecKeyVerifySignature(key,
                                           .ecdsaSignatureMessageX962SHA256,
                                           payload as CFData,
                                           der as CFData,
                                           &error)
            XCTAssertFalse(ok, "scope \(i)'s key should not verify scope 0's signature")
        }
    }

    // MARK: - In-memory key-pair cache

    /// Warm hit must return the exact same cached instance (object identity), not merely
    /// an equivalent-but-distinct wrapper — a fresh `DPoPKeyPair` would mean the lookup
    /// re-hit the Keychain and re-acquired the barrier lock.
    func test_givenCachedKeyPair_whenFetchedAgain_thenSameInstanceReturned() throws {
        let scope = "cache-warm-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let first = try DPoPKeyStore.shared.keyPair(forScope: scope)
        let second = try DPoPKeyStore.shared.keyPair(forScope: scope)
        XCTAssertTrue(first === second, "warm hit must return the identical cached instance")
    }

    /// N concurrent cold callers for a not-yet-cached scope must converge on exactly one
    /// generated instance — the barrier's double-check must prevent a double-mint race.
    func test_givenConcurrentCallers_whenGenerateOrLoad_thenSameCachedInstance() throws {
        let scope = "cache-concurrent-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let iterations = 50
        var results: [DPoPKeyPair?] = Array(repeating: nil, count: iterations)
        let lock = NSLock()

        // `concurrentPerform` genuinely runs the closures in parallel (unlike serial-prone
        // `async` dispatch), so multiple cold callers actually race the barrier's double-check.
        DispatchQueue.concurrentPerform(iterations: iterations) { i in
            if let kp = try? DPoPKeyStore.shared.keyPair(forScope: scope) {
                lock.lock(); results[i] = kp; lock.unlock()
            }
        }

        let resolved = results.compactMap { $0 }
        XCTAssertEqual(resolved.count, iterations, "every concurrent caller should get a keypair")
        let first = try XCTUnwrap(resolved.first)
        for result in resolved.dropFirst() {
            XCTAssertTrue(result === first, "all concurrent cold callers must converge on the same cached instance")
        }
    }

    /// Deleting a scope must evict its cached handle — the next fetch must not resurrect
    /// the pre-delete instance, and must mint a genuinely new key pair.
    func test_givenCachedKeyPair_whenDeleted_thenNextFetchGeneratesNew() throws {
        let scope = "cache-delete-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let first = try DPoPKeyStore.shared.keyPair(forScope: scope)
        DPoPKeyStore.shared.delete(forScope: scope)
        let regenerated = try DPoPKeyStore.shared.keyPair(forScope: scope)
        XCTAssertFalse(first === regenerated, "delete must evict the cache, not just leave a stale handle live")
        let firstJwk = try Encryptor.jwkP256(from: first.publicKey)
        let regenJwk = try Encryptor.jwkP256(from: regenerated.publicKey)
        XCTAssertNotEqual(firstJwk, regenJwk, "post-delete key pair must have a different public key")
    }

    /// Clearing the in-memory cache (simulating a process restart) must reload the same
    /// persistent Keychain-backed key on the next fetch, and re-cache it for subsequent
    /// warm hits.
    func test_givenMemoryCacheCleared_whenFetched_thenSamePersistentKeyReloaded() throws {
        let scope = "cache-reset-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let first = try DPoPKeyStore.shared.keyPair(forScope: scope)
        let firstJwk = try Encryptor.jwkP256(from: first.publicKey)

        DPoPKeyStore.shared.clearInMemoryCache()

        let reloaded = try DPoPKeyStore.shared.keyPair(forScope: scope)
        let reloadedJwk = try Encryptor.jwkP256(from: reloaded.publicKey)
        XCTAssertEqual(firstJwk, reloadedJwk, "cache-reset reload must return the same persistent key")

        let rewarmed = try DPoPKeyStore.shared.keyPair(forScope: scope)
        XCTAssertTrue(reloaded === rewarmed, "the reloaded instance must be re-cached for subsequent warm hits")
    }

    /// `hasKeyPair` must short-circuit on a cache hit. To prove this is genuinely the
    /// cache-first path (and not just the pre-change Keychain lookup — which would also
    /// pass while the persisted key exists), remove the persisted key *out of band* via
    /// `KeyGenerator`, bypassing `delete(forScope:)` so the in-memory cache is NOT evicted:
    /// the cache-first path must still report `true`, whereas the Keychain-only
    /// implementation would report `false`. Clearing the cache then falls back to the
    /// Keychain and reports the now-absent key.
    func test_givenCachedKeyPair_whenPersistentKeyRemovedOutOfBand_thenCacheStillReportsPresentUntilCleared() throws {
        let scope = "cache-haskey-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }

        // Absent before any key exists; empty scope is always false.
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: scope))
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: ""))

        // Warm the in-process cache.
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)
        XCTAssertTrue(DPoPKeyStore.shared.hasKeyPair(forScope: scope))

        // Remove the persisted key directly, WITHOUT going through delete(forScope:), so the
        // cache entry survives. The Keychain-only implementation would now return false.
        _ = try KeyGenerator.removeECKeyPair(name: DPoPKeyStore.keyName(for: scope))
        XCTAssertTrue(DPoPKeyStore.shared.hasKeyPair(forScope: scope),
                      "a cache hit must satisfy hasKeyPair even after the persistent key is gone")

        // Evict the cache: hasKeyPair now falls back to the Keychain and sees the absence.
        DPoPKeyStore.shared.clearInMemoryCache()
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: scope),
                       "after clearing the cache, hasKeyPair must reflect the now-absent persistent key")
    }

    // MARK: - Nonce cache

    func test_givenScopedNonce_whenSameUrlSameScope_thenReturnsCachedValue() {
        DPoPNonceCache.shared.setNonce("nonceA", htu: tokenURL, scope: testScope)
        XCTAssertEqual(DPoPNonceCache.shared.nonce(htu: tokenURL, scope: testScope), "nonceA")
    }

    func test_givenScopedNonce_whenDifferentScope_thenReturnsNil() {
        DPoPNonceCache.shared.setNonce("nonceA", htu: tokenURL, scope: testScope)
        XCTAssertNil(DPoPNonceCache.shared.nonce(htu: tokenURL, scope: "other-scope"))
    }

    func test_givenNonceForUrlWithQuery_whenLookedUpByCleanUrl_thenMatches() {
        let messy = URL(string: tokenURL.absoluteString + "?foo=bar")!
        DPoPNonceCache.shared.setNonce("nonceB", htu: messy, scope: testScope)
        XCTAssertEqual(DPoPNonceCache.shared.nonce(htu: tokenURL, scope: testScope), "nonceB")
    }

    func test_givenNoncesForMultipleUrls_whenLatestRequested_thenReturnsMostRecentWrite() {
        let resourceURL = URL(string: "https://example.my.salesforce.com/services/data/v66.0")!

        DPoPNonceCache.shared.setNonce("token-nonce", htu: tokenURL, scope: testScope)
        DPoPNonceCache.shared.setNonce("resource-nonce", htu: resourceURL, scope: testScope)
        XCTAssertEqual(DPoPNonceCache.shared.latest(forScope: testScope), "resource-nonce")

        DPoPNonceCache.shared.setNonce("rotated-token-nonce", htu: tokenURL, scope: testScope)
        XCTAssertEqual(DPoPNonceCache.shared.latest(forScope: testScope), "rotated-token-nonce")
    }

    func test_givenMoreThanMaximumNonces_whenCapacityExceeded_thenLeastRecentlyWrittenIsEvicted() {
        let urls = (0...DPoPNonceCache.maximumEntriesPerScope).map {
            URL(string: "https://example.my.salesforce.com/resource/\($0)")!
        }

        for (index, url) in urls.enumerated() {
            DPoPNonceCache.shared.setNonce("nonce-\(index)", htu: url, scope: testScope)
        }

        XCTAssertNil(DPoPNonceCache.shared.nonce(htu: urls[0], scope: testScope))
        XCTAssertEqual(DPoPNonceCache.shared.nonce(htu: urls[1], scope: testScope), "nonce-1")
        XCTAssertEqual(DPoPNonceCache.shared.latest(forScope: testScope),
                       "nonce-\(DPoPNonceCache.maximumEntriesPerScope)")
    }

    func test_givenRewrittenNonce_whenCapacityExceeded_thenRewriteRefreshesEvictionOrder() {
        let urls = (0...DPoPNonceCache.maximumEntriesPerScope).map {
            URL(string: "https://example.my.salesforce.com/rewrite/\($0)")!
        }

        for (index, url) in urls.dropLast().enumerated() {
            DPoPNonceCache.shared.setNonce("nonce-\(index)", htu: url, scope: testScope)
        }
        DPoPNonceCache.shared.setNonce("rewritten", htu: urls[0], scope: testScope)
        DPoPNonceCache.shared.setNonce("overflow", htu: urls.last!, scope: testScope)

        XCTAssertEqual(DPoPNonceCache.shared.nonce(htu: urls[0], scope: testScope), "rewritten")
        XCTAssertNil(DPoPNonceCache.shared.nonce(htu: urls[1], scope: testScope))
        XCTAssertEqual(DPoPNonceCache.shared.latest(forScope: testScope), "overflow")
    }

    func test_givenNoncesAcrossScopes_whenClearForScope_thenOnlyMatchingScopeIsRemoved() {
        DPoPNonceCache.shared.setNonce("nA", htu: tokenURL, scope: testScope)
        DPoPNonceCache.shared.setNonce("nB", htu: tokenURL, scope: "other-scope")
        DPoPNonceCache.shared.clear(forScope: testScope)
        XCTAssertNil(DPoPNonceCache.shared.nonce(htu: tokenURL, scope: testScope))
        XCTAssertEqual(DPoPNonceCache.shared.nonce(htu: tokenURL, scope: "other-scope"), "nB")
        DPoPNonceCache.shared.clear(forScope: "other-scope")
    }

    func test_givenConcurrentReadsAndWrites_whenNonceCacheAccessed_thenStateRemainsConsistent() {
        let iterations = 200
        let urls = (0..<10).map { URL(string: "https://login.salesforce.com/services/oauth2/token?path=\($0)")! }
        let scopes = (0..<5).map { "concurrent-nonce-scope-\($0)" }
        defer { scopes.forEach { DPoPNonceCache.shared.clear(forScope: $0) } }

        DispatchQueue.concurrentPerform(iterations: iterations) { i in
            let url = urls[i % urls.count]
            let scope = scopes[i % scopes.count]
            switch i % 3 {
            case 0:
                DPoPNonceCache.shared.setNonce("nonce-\(i)", htu: url, scope: scope)
            case 1:
                _ = DPoPNonceCache.shared.nonce(htu: url, scope: scope)
            default:
                DPoPNonceCache.shared.clear(forScope: scope)
            }
        }

        // After the storm, write a known value and verify it round-trips. The point of
        // this test is to surface data races / crashes under TSan; the final assertion
        // is just a liveness check.
        let url = urls[0]
        let scope = scopes[0]
        DPoPNonceCache.shared.setNonce("final", htu: url, scope: scope)
        XCTAssertEqual(DPoPNonceCache.shared.nonce(htu: url, scope: scope), "final")
    }

    func test_givenConcurrentUniqueWrites_whenNonceCacheAccessed_thenCapacityRemainsBounded() {
        let scope = "concurrent-capacity-scope-\(UUID().uuidString)"
        let urlCount = DPoPNonceCache.maximumEntriesPerScope * 4
        let urls = (0..<urlCount).map {
            URL(string: "https://example.my.salesforce.com/concurrent/\($0)")!
        }
        defer { DPoPNonceCache.shared.clear(forScope: scope) }

        DispatchQueue.concurrentPerform(iterations: urlCount) { index in
            DPoPNonceCache.shared.setNonce("nonce-\(index)", htu: urls[index], scope: scope)
            _ = DPoPNonceCache.shared.latest(forScope: scope)
        }

        let retainedCount = urls.reduce(into: 0) { count, url in
            if DPoPNonceCache.shared.nonce(htu: url, scope: scope) != nil {
                count += 1
            }
        }
        XCTAssertEqual(retainedCount, DPoPNonceCache.maximumEntriesPerScope)
        XCTAssertNotNil(DPoPNonceCache.shared.latest(forScope: scope))
    }

    // MARK: - Decorator gating + nonce challenge detection

    func test_givenNoTokenTypeAndNoKeyMaterial_whenDecorate_thenNoHeaderAttached() throws {
        // Fresh scope: no key material, no tokenType. Both predicate signals off → skip.
        // Global usesDPoP is intentionally ignored — the gate is per-credential state now.
        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "POST"
        try DPoPRequestDecorator.decorate(req, scope: testScope)
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenKeyMaterialPresent_whenDecorate_thenDPoPHeaderAttached() throws {
        // Simulates the fresh-login flow after `/authorize` (which mints the key pair via
        // dpop_jkt) but before `/token` returns a tokenType. Presence of key material alone
        // is sufficient to gate proof attachment.
        _ = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "POST"
        try DPoPRequestDecorator.decorate(req, scope: testScope)
        let header = try XCTUnwrap(req.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(header.split(separator: ".").count, 3)
    }

    func test_givenTokenTypeDPoP_whenDecorate_thenDPoPHeaderAttachedRegardlessOfGlobalFlag() throws {
        // Simulates the refresh flow after a DPoP-bound credential has been persisted.
        // Global flag is off, but the credential's tokenType is "DPoP" → proof still attached.
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = false
        defer { SalesforceManager.shared.usesDPoP = prior }
        // A DPoP-bound credential always has its key minted at login; seed it so the load-only
        // decorate path finds a bound key instead of failing fast.
        _ = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "POST"
        try DPoPRequestDecorator.decorate(req, scope: testScope, tokenType: "DPoP", accessToken: nil)
        let header = try XCTUnwrap(req.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(header.split(separator: ".").count, 3)
    }

    func test_given401WithDPoPNonceHeader_whenIsNonceChallenge_thenTrue() {
        let resp = HTTPURLResponse(url: tokenURL,
                                   statusCode: 401,
                                   httpVersion: nil,
                                   headerFields: ["DPoP-Nonce": "fresh-nonce"])
        XCTAssertTrue(DPoPRequestDecorator.isNonceChallenge(statusCode: 401, body: nil, response: resp))
    }

    func test_given400WithUseDPoPNonceErrorBody_whenIsNonceChallenge_thenTrue() {
        let body = "{\"error\":\"use_dpop_nonce\"}".data(using: .utf8)
        let resp = HTTPURLResponse(url: tokenURL, statusCode: 400, httpVersion: nil, headerFields: nil)
        XCTAssertTrue(DPoPRequestDecorator.isNonceChallenge(statusCode: 400, body: body, response: resp))
    }

    func test_given200OK_whenIsNonceChallenge_thenFalse() {
        let resp = HTTPURLResponse(url: tokenURL, statusCode: 200, httpVersion: nil, headerFields: nil)
        XCTAssertFalse(DPoPRequestDecorator.isNonceChallenge(statusCode: 200, body: nil, response: resp))
    }

    func test_givenResponseWithDPoPNonce_whenHarvest_thenCacheUpdated() {
        let resp = HTTPURLResponse(url: tokenURL,
                                   statusCode: 200,
                                   httpVersion: nil,
                                   headerFields: ["DPoP-Nonce": "harvested-nonce"])
        DPoPRequestDecorator.harvestNonce(from: resp, requestURL: tokenURL, scope: testScope)
        XCTAssertEqual(DPoPNonceCache.shared.nonce(htu: tokenURL, scope: testScope), "harvested-nonce")
    }

    // MARK: - applyAuthHeaders

    func test_givenDPoPTokenType_whenApplyAuthHeaders_thenDPoPSchemeAndProofAttached() throws {
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = true
        defer { SalesforceManager.shared.usesDPoP = prior }

        // Seed the bound key — a DPoP credential's key is minted at login; the load-only
        // applyAuthHeaders path requires it present.
        _ = try DPoPKeyStore.shared.keyPair(forScope: testScope)
        let req = NSMutableURLRequest(url: URL(string: "https://example.salesforce.com/services/data/v60.0/sobjects/Account")!)
        req.httpMethod = "GET"
        let token = "00DXX0000000000!ARQAQGyAccessTokenLiteralValue"
        try DPoPRequestDecorator.applyAuthHeaders(req,
                                                  scope: testScope,
                                                  accessToken: token,
                                                  tokenType: "DPoP")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "DPoP \(token)")
        let proof = try XCTUnwrap(req.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(proof.split(separator: ".").count, 3)

        let payload = try decodeBase64UrlJSON(String(proof.split(separator: ".")[1]))
        let ath = try XCTUnwrap(payload["ath"] as? String)
        let expected = (((token.data(using: .utf8)! as NSData)
                            .sfsdk_sha256()!) as NSData).sfsdk_base64UrlString()
        XCTAssertEqual(ath, expected)
    }

    func test_givenBearerTokenType_whenApplyAuthHeaders_thenBearerSchemeNoProof() throws {
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = true
        defer { SalesforceManager.shared.usesDPoP = prior }

        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req,
                                                  scope: testScope,
                                                  accessToken: "tok-abc",
                                                  tokenType: "Bearer")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok-abc")
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenNilTokenType_whenApplyAuthHeaders_thenBearerSchemeNoProof() throws {
        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req,
                                                  scope: testScope,
                                                  accessToken: "tok-abc",
                                                  tokenType: nil)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok-abc")
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenEmptyAccessToken_whenApplyAuthHeaders_thenNoHeadersStamped() throws {
        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req,
                                                  scope: testScope,
                                                  accessToken: "",
                                                  tokenType: "DPoP")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenNilAccessToken_whenApplyAuthHeaders_thenNoHeadersStamped() throws {
        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req,
                                                  scope: testScope,
                                                  accessToken: nil,
                                                  tokenType: "DPoP")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    // MARK: - applyAuthHeaders(_:credentials:)

    func test_givenDefaultUiSidPolicy_whenResolvingPaths_thenAlwaysFalse() {
        let manager = SalesforceManager.shared
        let priorPolicy = manager.uiSidBearerPathPolicy
        manager.uiSidBearerPathPolicy = nil
        defer { manager.uiSidBearerPathPolicy = priorPolicy }

        XCTAssertFalse(manager.shouldUseUiSidBearer(forPath: "/services/data"))
        XCTAssertFalse(manager.shouldUseUiSidBearer(forPath: "/any/path"))
        XCTAssertFalse(manager.shouldUseUiSidBearer(forPath: "/"))
    }

    func test_givenCustomUiSidPolicy_whenResolvingPath_thenOverrideIsUsed() {
        let manager = SalesforceManager.shared
        let priorPolicy = manager.uiSidBearerPathPolicy
        var receivedPath: String?
        manager.uiSidBearerPathPolicy = { path in
            receivedPath = path
            return path == "/services/custom"
        }
        defer { manager.uiSidBearerPathPolicy = priorPolicy }

        XCTAssertTrue(manager.shouldUseUiSidBearer(forPath: "/services/custom"))
        XCTAssertEqual(receivedPath, "/services/custom")
        XCTAssertFalse(manager.shouldUseUiSidBearer(forPath: "/other/path"))
    }

    func test_givenDPoPCredentialsWithUiSidAndSelectedPath_whenApplyAuthHeaders_thenBearerUiSidAndNoProof() throws {
        let manager = SalesforceManager.shared
        let priorPolicy = manager.uiSidBearerPathPolicy
        manager.uiSidBearerPathPolicy = { _ in true }
        defer { manager.uiSidBearerPathPolicy = priorPolicy }

        let scope = "creds-dpop-ui-sid-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = "dpop-access-token"
        creds.tokenType = "DPoP"
        creds.uiSid = "ui-session-id"
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let req = NSMutableURLRequest(url: URL(string: "https://example.salesforce.com/services/session?target=/services/data")!)
        req.httpMethod = "GET"
        req.setValue("stale-proof", forHTTPHeaderField: "DPoP")
        try DPoPRequestDecorator.applyAuthHeaders(req, credentials: creds)

        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer ui-session-id")
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenDPoPCredentialsWithUiSidAndUnselectedPath_whenApplyAuthHeaders_thenDPoPAccessTokenAndProof() throws {
        let manager = SalesforceManager.shared
        let priorPolicy = manager.uiSidBearerPathPolicy
        manager.uiSidBearerPathPolicy = nil
        defer { manager.uiSidBearerPathPolicy = priorPolicy }

        let scope = "creds-dpop-ui-sid-unselected-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = "dpop-access-token"
        creds.tokenType = "DPoP"
        creds.uiSid = "ui-session-id"
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let req = NSMutableURLRequest(url: URL(string: "https://example.salesforce.com/services/data/v60.0")!)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req, credentials: creds)

        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "DPoP dpop-access-token")
        XCTAssertNotNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenIneligibleCredentials_whenApplyAuthHeaders_thenUiSidPolicyIsNotCalled() throws {
        let manager = SalesforceManager.shared
        let priorPolicy = manager.uiSidBearerPathPolicy
        var policyCallCount = 0
        manager.uiSidBearerPathPolicy = { _ in
            policyCallCount += 1
            return true
        }
        defer { manager.uiSidBearerPathPolicy = priorPolicy }

        let dpopScope = "creds-dpop-no-ui-sid-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: dpopScope) }
        let dpopCreds = OAuthCredentials(identifier: dpopScope, clientId: "CLIENT_ID", encrypted: false)!
        dpopCreds.accessToken = "dpop-access-token"
        dpopCreds.tokenType = "DPoP"
        dpopCreds.uiSid = ""
        _ = try DPoPKeyStore.shared.keyPair(forScope: dpopScope)

        let dpopRequest = NSMutableURLRequest(url: URL(string: "https://example.salesforce.com/services/session")!)
        dpopRequest.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(dpopRequest, credentials: dpopCreds)

        let transitionScope = "creds-transition-ui-sid-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: transitionScope) }
        let transitionCreds = OAuthCredentials(identifier: transitionScope, clientId: "CLIENT_ID", encrypted: false)!
        transitionCreds.accessToken = "transition-access-token"
        transitionCreds.uiSid = "transition-ui-session-id"
        _ = try DPoPKeyStore.shared.keyPair(forScope: transitionScope)
        let transitionRequest = NSMutableURLRequest(url: URL(string: "https://example.salesforce.com/services/session")!)
        transitionRequest.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(transitionRequest, credentials: transitionCreds)

        let bearerCreds = OAuthCredentials(identifier: "creds-bearer-ui-sid-\(UUID().uuidString)", clientId: "CLIENT_ID", encrypted: false)!
        bearerCreds.accessToken = "bearer-access-token"
        bearerCreds.tokenType = "Bearer"
        bearerCreds.uiSid = "stale-ui-session-id"
        let bearerRequest = NSMutableURLRequest(url: URL(string: "https://example.salesforce.com/services/session")!)
        bearerRequest.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(bearerRequest, credentials: bearerCreds)

        XCTAssertEqual(policyCallCount, 0)
        XCTAssertEqual(dpopRequest.value(forHTTPHeaderField: "Authorization"), "DPoP dpop-access-token")
        XCTAssertNotNil(dpopRequest.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(transitionRequest.value(forHTTPHeaderField: "Authorization"), "DPoP transition-access-token")
        XCTAssertNotNil(transitionRequest.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(bearerRequest.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-access-token")
        XCTAssertNil(bearerRequest.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenCustomPolicyChangesBetweenRestRequestPreparations_whenPreparedAgain_thenAuthenticationIsReevaluated() throws {
        let manager = SalesforceManager.shared
        let priorPolicy = manager.uiSidBearerPathPolicy
        var policyCallCount = 0
        manager.uiSidBearerPathPolicy = { _ in
            policyCallCount += 1
            return policyCallCount == 2
        }
        defer { manager.uiSidBearerPathPolicy = priorPolicy }

        let scope = "rest-dpop-policy-replay-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = "dpop-access-token"
        creds.tokenType = "DPoP"
        creds.uiSid = "ui-session-id"
        creds.instanceUrl = URL(string: "https://example.salesforce.com")
        creds.userId = "USERID"
        creds.organizationId = "ORGID"
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let account = UserAccount(credentials: creds)
        let request = RestRequest(method: .GET,
                                  path: "https://example.salesforce.com/services/custom",
                                  queryParams: nil)
        let firstAttempt = try XCTUnwrap(request.prepare(forSend: account))
        XCTAssertEqual(firstAttempt.value(forHTTPHeaderField: "Authorization"), "DPoP dpop-access-token")
        XCTAssertNotNil(firstAttempt.value(forHTTPHeaderField: "DPoP"))

        let replayAttempt = try XCTUnwrap(request.prepare(forSend: account))
        XCTAssertEqual(policyCallCount, 2)
        XCTAssertEqual(replayAttempt.value(forHTTPHeaderField: "Authorization"), "Bearer ui-session-id")
        XCTAssertNil(replayAttempt.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenDPoPCredentials_whenApplyAuthHeadersWithCredentials_thenBothHeadersSet() throws {
        let scope = "creds-dpop-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = "00DXX0000000000!ARQ.dpop.access.token"
        creds.tokenType = "DPoP"
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let req = NSMutableURLRequest(url: URL(string: "https://example.salesforce.com/services/data/v60.0/sobjects/Account")!)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req, credentials: creds)

        let auth = try XCTUnwrap(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(auth.hasPrefix("DPoP "))
        let proof = try XCTUnwrap(req.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(proof.split(separator: ".").count, 3)
    }

    func test_givenBearerCredentials_whenApplyAuthHeadersWithCredentials_thenOnlyAuthorizationHeader() throws {
        let scope = "creds-bearer-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = "bearer-only-access-token"
        creds.tokenType = "Bearer"

        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req, credentials: creds)

        let auth = try XCTUnwrap(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(auth.hasPrefix("Bearer "))
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenDPoPCredentials_usesDPoPFalse_whenApplyAuthHeadersWithCredentials_thenProofStillAttached() throws {
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = false
        defer { SalesforceManager.shared.usesDPoP = prior }

        let scope = "creds-dpop-flagoff-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = "00DXX0000000000!ARQ.dpop.access.token"
        creds.tokenType = "DPoP"
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req, credentials: creds)

        XCTAssertNotNil(req.value(forHTTPHeaderField: "DPoP"),
                        "Proof gating is per-credential, not the global usesDPoP flag")
    }

    func test_givenNilTokenType_withKeypair_whenApplyAuthHeadersWithCredentials_thenProofAttached() throws {
        let scope = "creds-niltype-keypair-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = "00DXX0000000000!ARQ.dpop.access.token"
        // tokenType left nil.
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req, credentials: creds)

        XCTAssertNotNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    func test_givenNilTokenType_noKeypair_whenApplyAuthHeadersWithCredentials_thenBearerOnly() throws {
        let scope = "creds-niltype-nokeypair-\(UUID().uuidString)"
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = "bearer-only-access-token"
        // tokenType left nil, no keypair seeded.

        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req, credentials: creds)

        let auth = try XCTUnwrap(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(auth.hasPrefix("Bearer "))
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"))
    }

    // MARK: - Identity service loop-prevention

    /// Loop regression: under DPoP-bound credentials, an identity request must go out
    /// stamped `Authorization: DPoP <token>` with a valid `ath` claim — the same outbound
    /// shape any other DPoP-aware site uses. The loop happened previously when the
    /// identity site stamped `Bearer <dpop-bound-token>` instead, and the server returned
    /// 401, the SDK refreshed, retried with `Bearer` again, and looped.
    func test_givenDPoPCredentials_whenIdentityRequestStamped_thenAuthorizationIsDPoPAndAthMatches() throws {
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = true
        defer { SalesforceManager.shared.usesDPoP = prior }

        let scope = "sc3-\(UUID().uuidString)"
        let token = "00DXX0000000000!ARQAQGyAccessTokenLiteralValue"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        // Bound credential: seed the key the load-only path requires.
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let identityURL = URL(string: "https://login.salesforce.com/id/00D000000000000/005000000000000")!
        let req = NSMutableURLRequest(url: identityURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req,
                                                  scope: scope,
                                                  accessToken: token,
                                                  tokenType: "DPoP")

        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "DPoP \(token)",
                       "Identity must use DPoP scheme under a DPoP-bound token; Bearer here is what produced the original loop.")
        let proof = try XCTUnwrap(req.value(forHTTPHeaderField: "DPoP"))
        let payload = try decodeBase64UrlJSON(String(proof.split(separator: ".")[1]))
        let ath = try XCTUnwrap(payload["ath"] as? String)
        let expected = (((token.data(using: .utf8)! as NSData)
                            .sfsdk_sha256()!) as NSData).sfsdk_base64UrlString()
        XCTAssertEqual(ath, expected)
    }

    func test_givenGlobalFlagOffButTokenTypeDPoP_whenApplyAuthHeaders_thenProofStillAttached() throws {
        // With the credential-state gate in place, the proof follows the tokenType — a
        // DPoP-bound credential always gets a proof, even if the process-wide usesDPoP
        // switch was flipped off (e.g. after an app upgrade / config change).
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = false
        defer { SalesforceManager.shared.usesDPoP = prior }
        // Bound credential: seed the key the load-only path requires.
        _ = try DPoPKeyStore.shared.keyPair(forScope: testScope)

        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "GET"
        try DPoPRequestDecorator.applyAuthHeaders(req,
                                                  scope: testScope,
                                                  accessToken: "tok-abc",
                                                  tokenType: "DPoP")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "DPoP tok-abc")
        let proof = try XCTUnwrap(req.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(proof.split(separator: ".").count, 3,
                       "Proof must be attached whenever tokenType == DPoP, regardless of global flag")
    }

    // MARK: - SFRestRequest end-to-end

    func test_givenDPoPCredentials_whenPrepareRestRequest_thenAuthorizationIsDPoPAndProofAttached() throws {
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = true
        defer { SalesforceManager.shared.usesDPoP = prior }

        let scope = "rest-dpop-\(UUID().uuidString)"
        let creds = OAuthCredentials(identifier: scope,
                                     clientId: "CLIENT_ID",
                                     encrypted: false)!
        creds.accessToken = "00DXX0000000000!ARQ.dpop.access.token"
        creds.tokenType = "DPoP"
        creds.instanceUrl = URL(string: "https://example.salesforce.com")
        creds.userId = "USERID"
        creds.organizationId = "ORGID"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        // Bound credential: seed the key the load-only REST path requires.
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let account = UserAccount(credentials: creds)
        let request = RestRequest(method: .GET,
                                  path: "/services/data/v60.0/sobjects/Account",
                                  queryParams: nil)
        let urlRequest = try XCTUnwrap(request.prepare(forSend: account))

        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Authorization"),
                       "DPoP \(creds.accessToken!)")
        let proof = try XCTUnwrap(urlRequest.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(proof.split(separator: ".").count, 3)
        let payload = try decodeBase64UrlJSON(String(proof.split(separator: ".")[1]))
        let ath = try XCTUnwrap(payload["ath"] as? String)
        let expected = (((creds.accessToken!.data(using: .utf8)! as NSData)
                            .sfsdk_sha256()!) as NSData).sfsdk_base64UrlString()
        XCTAssertEqual(ath, expected)
    }

    func test_givenBearerCredentials_whenPrepareRestRequest_thenAuthorizationIsBearerNoProof() throws {
        let creds = OAuthCredentials(identifier: "rest-bearer-\(UUID().uuidString)",
                                     clientId: "CLIENT_ID",
                                     encrypted: false)!
        creds.accessToken = "bearer-only-access-token"
        // tokenType left nil — the Bearer baseline.
        creds.instanceUrl = URL(string: "https://example.salesforce.com")
        creds.userId = "USERID"
        creds.organizationId = "ORGID"

        let account = UserAccount(credentials: creds)
        let request = RestRequest(method: .GET,
                                  path: "/services/data/v60.0/sobjects/Account",
                                  queryParams: nil)
        let urlRequest = try XCTUnwrap(request.prepare(forSend: account))

        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Authorization"),
                       "Bearer \(creds.accessToken!)")
        XCTAssertNil(urlRequest.value(forHTTPHeaderField: "DPoP"),
                     "Bearer credentials must not attach a DPoP header")
    }

    // A DPoP-bound credential MUST attach a proof on the outbound REST request even
    // when the process-wide `usesDPoP` flag has been flipped OFF. Locks in the fix — the
    // gate is per-credential state, not the global flag.
    func test_givenGlobalFlagOffAndDPoPCredential_whenPrepareRestRequest_thenAuthorizationIsDPoPAndProofAttached() throws {
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = false
        defer { SalesforceManager.shared.usesDPoP = prior }

        let scope = "rest-dpop-flagoff-\(UUID().uuidString)"
        let creds = OAuthCredentials(identifier: scope,
                                     clientId: "CLIENT_ID",
                                     encrypted: false)!
        creds.accessToken = "00DXX0000000000!ARQ.dpop.access.token"
        creds.tokenType = "DPoP"
        creds.instanceUrl = URL(string: "https://example.salesforce.com")
        creds.userId = "USERID"
        creds.organizationId = "ORGID"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        // Bound credential: seed the key the load-only REST path requires.
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        let account = UserAccount(credentials: creds)
        let request = RestRequest(method: .GET,
                                  path: "/services/data/v60.0/sobjects/Account",
                                  queryParams: nil)
        let urlRequest = try XCTUnwrap(request.prepare(forSend: account))

        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Authorization"),
                       "DPoP \(creds.accessToken!)",
                       "Authorization scheme must follow credentials.tokenType even when the global usesDPoP flag is off")
        let proof = try XCTUnwrap(urlRequest.value(forHTTPHeaderField: "DPoP"),
                                  "DPoP proof header must be attached for a DPoP-bound credential even with global usesDPoP flag off")
        XCTAssertEqual(proof.split(separator: ".").count, 3)
    }

    // A Bearer credential MUST NOT get a DPoP header regardless of the global flag.
    func test_givenBearerCredential_whenPrepareRestRequest_thenNoDPoPHeaderRegardlessOfGlobalFlag() throws {
        let prior = SalesforceManager.shared.usesDPoP
        defer { SalesforceManager.shared.usesDPoP = prior }

        for flag in [true, false] {
            SalesforceManager.shared.usesDPoP = flag
            let creds = OAuthCredentials(identifier: "rest-bearer-matrix-\(UUID().uuidString)",
                                         clientId: "CLIENT_ID",
                                         encrypted: false)!
            creds.accessToken = "bearer-only-access-token"
            // tokenType left nil, no keyPair seeded — Bearer baseline.
            creds.instanceUrl = URL(string: "https://example.salesforce.com")
            creds.userId = "USERID"
            creds.organizationId = "ORGID"

            let account = UserAccount(credentials: creds)
            let request = RestRequest(method: .GET,
                                      path: "/services/data/v60.0/sobjects/Account",
                                      queryParams: nil)
            let urlRequest = try XCTUnwrap(request.prepare(forSend: account), "flag=\(flag)")

            XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Authorization"),
                           "Bearer \(creds.accessToken!)",
                           "Bearer credential must yield `Authorization: Bearer <token>` (flag=\(flag))")
            XCTAssertNil(urlRequest.value(forHTTPHeaderField: "DPoP"),
                         "Bearer credential must not attach a DPoP header (flag=\(flag))")
        }
    }

    // MARK: - Log redaction

    /// Captures every line submitted to `SFSDKCoreLogger` during the four-site DPoP flow
    /// and asserts none contain the access token, the proof JWT, the embedded JWK
    /// (`jwk`/`jkt`/coordinate `x`/`y`), or the `ath` thumbprint. Per CLAUDE.md the SDK must
    /// never log credentials.
    func test_givenDPoPBoundFlow_whenAllSitesStampHeaders_thenLoggerCapturesNoSecrets() throws {
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = true
        defer {
            SalesforceManager.shared.usesDPoP = prior
            // SFLogger caches per-component loggers; swapping the factory alone won't
            // re-route messages from already-cached components. Flush so the recorder
            // installed by this test stops receiving messages emitted by sibling tests.
            SalesforceLogger.setLogReceiverFactory(NoOpLogReceiverFactory())
            SalesforceLogger.clearAllComponents()
        }

        let recorder = RecordingLogReceiver()
        let factory = RecordingLogReceiverFactory(receiver: recorder)
        SalesforceLogger.setLogReceiverFactory(factory)
        // Force cached per-component loggers to re-bind to the recording factory above.
        // Without this flush, components that logged earlier in the run would keep
        // their old receiver and the recorder would silently observe nothing.
        SalesforceLogger.clearAllComponents()

        let scope = "redaction-\(UUID().uuidString)"
        let token = "00DXX0000000000!ARQ.redactionTestSecret.AccessTokenLiteralValue"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        // Bound credential: seed the key the load-only paths require.
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)

        // Site 1 — REST (SFRestRequest.prepare)
        let creds = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        creds.accessToken = token
        creds.tokenType = "DPoP"
        creds.instanceUrl = URL(string: "https://example.salesforce.com")
        creds.userId = "USERID"
        creds.organizationId = "ORGID"
        let account = UserAccount(credentials: creds)
        let restRequest = RestRequest(method: .GET,
                                      path: "/services/data/v60.0/sobjects/Account",
                                      queryParams: nil)
        let restURLRequest = try XCTUnwrap(restRequest.prepare(forSend: account))
        let restProof = try XCTUnwrap(restURLRequest.value(forHTTPHeaderField: "DPoP"))

        // Sites 2, 3, 4 — Identity / photo / userinfo all funnel through applyAuthHeaders.
        // Run the helper directly to exercise the same code path the production sites use.
        for path in ["/id/00D000000000000/005000000000000",
                     "/profilephoto/Q3a000000000000/F",
                     "/services/oauth2/userinfo"] {
            let req = NSMutableURLRequest(url: URL(string: "https://example.salesforce.com\(path)")!)
            req.httpMethod = "GET"
            try DPoPRequestDecorator.applyAuthHeaders(req,
                                                     scope: scope,
                                                     accessToken: token,
                                                     tokenType: "DPoP")
        }

        let proofSegments = restProof.split(separator: ".")
        XCTAssertEqual(proofSegments.count, 3)
        let header = try decodeBase64UrlJSON(String(proofSegments[0]))
        let payload = try decodeBase64UrlJSON(String(proofSegments[1]))
        let jwk = try XCTUnwrap(header["jwk"] as? [String: String])
        let jwkX = try XCTUnwrap(jwk["x"])
        let jwkY = try XCTUnwrap(jwk["y"])
        let ath = try XCTUnwrap(payload["ath"] as? String)

        // Forbidden substrings: the access token, the full proof, and the JWK material that
        // (when hashed) becomes the `jkt` thumbprint binding the token.
        let forbidden: [(String, String)] = [
            ("access token", token),
            ("DPoP proof JWS", restProof),
            ("ath claim", ath),
            ("JWK x coordinate", jwkX),
            ("JWK y coordinate", jwkY),
        ]
        let allLines = recorder.snapshot()
        for line in allLines {
            for (label, secret) in forbidden {
                XCTAssertFalse(line.contains(secret),
                               "\(label) leaked into log line: \(line)")
            }
        }
    }

    func test_givenBearerCredentialsAndPhotoResponseWithStrayNonceHeader_whenRetrieveUserPhoto_thenCacheStaysEmpty() throws {
        // The user-photo path harvests DPoP-Nonce headers from responses. Under a Bearer
        // login it must NOT touch the DPoP nonce cache, even if the photo CDN happens to
        // emit a stray DPoP-Nonce header — the cache is DPoP-scoped state that Bearer
        // sessions must leave untouched (Bearer-path backward compatibility).
        let prior = SalesforceManager.shared.usesDPoP
        SalesforceManager.shared.usesDPoP = true
        defer { SalesforceManager.shared.usesDPoP = prior }

        let scope = "photo-bearer-\(UUID().uuidString)"
        defer { DPoPNonceCache.shared.clear(forScope: scope) }
        let photoURL = URL(string: "https://example.salesforce.com/profilephoto/T/F/abc/200")!

        let identifier = NetworkEphemeralInstanceIdentifier
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedURLProtocol.self] + (config.protocolClasses ?? [])
        ScriptedURLProtocol.installScripts([
            .init(statusCode: 200,
                  headers: ["DPoP-Nonce": "should-not-cache"],
                  body: Data())
        ], identifier: identifier)
        Network.setSessionConfiguration(config, identifier: identifier)
        defer {
            Network.removeSharedInstance(forIdentifier: identifier)
            ScriptedURLProtocol.removeScripts(identifier: identifier)
        }

        let creds = OAuthCredentials(identifier: scope,
                                     clientId: "CLIENT_ID",
                                     encrypted: false)!
        creds.accessToken = "bearer-photo-token"
        // tokenType left nil — the Bearer baseline.
        creds.instanceUrl = URL(string: "https://example.salesforce.com")
        creds.userId = "USERID"
        creds.organizationId = "ORGID"
        creds.identityUrl = URL(string: "https://login.salesforce.com/id/ORGID/USERID")

        let account = UserAccount(credentials: creds)
        account.idData = IdentityData(jsonDict: [
            "user_id": "USERID",
            "organization_id": "ORGID",
            "photos": [
                "thumbnail": photoURL.absoluteString
            ]
        ])

        let manager = UserAccountManager.shared
        manager.perform(NSSelectorFromString("retrieveUserPhotoIfNeeded:"), with: account)

        // The photo path is fire-and-forget (no completion block to await). The bug, if
        // present, manifests as a synchronous cache write inside the dataResponseBlock —
        // so we poll the cache with a predicate expectation that flips to true on a leak.
        // If the gate is in place, the predicate never flips and the wait times out
        // (the negative outcome we want), at which point we assert the cache is still nil.
        let leakDetected = XCTNSPredicateExpectation(predicate: NSPredicate(block: { _, _ in
            DPoPNonceCache.shared.nonce(htu: photoURL, scope: scope) != nil
        }), object: nil)
        leakDetected.isInverted = true
        wait(for: [leakDetected], timeout: 2.0)

        XCTAssertEqual(ScriptedURLProtocol.requestCount(identifier: identifier), 1,
                       "photo request must have been issued exactly once")
        XCTAssertNil(DPoPNonceCache.shared.nonce(htu: photoURL, scope: scope),
                     "Bearer photo response must not write to the DPoP nonce cache")
    }

    // MARK: - Test key fixture (RFC 6979 §A.2.5 P-256 point)

    /// P-256 public key point (X, Y) from RFC 6979 §A.2.5. Fixed across all
    /// runs, so tests derived from it can compare against a precomputed
    /// RFC 7638 thumbprint fixture below.
    private static let testKeyXHex =
        "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6"
    private static let testKeyYHex =
        "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299"

    /// Precomputed offline (Python: base64url(SHA-256(canonical_json(jwk)))) using
    /// the RFC 7638 canonical form `{"crv":"P-256","kty":"EC","x":"…","y":"…"}`.
    /// If this value ever changes without a corresponding RFC 7638 spec change,
    /// something canonicalization-related has drifted in the implementation.
    private static let expectedThumbprintForTestKey =
        "DOvxvJiAdIqVWIkFt5hDtCunXLF0BV4-JGv4f-ALSm0"

    /// Builds a P-256 `SecKey` public key from the fixed test point above,
    /// using the uncompressed SEC1 encoding `0x04 || X(32) || Y(32)`.
    private static func makeTestPublicKey() throws -> SecKey {
        let xBytes = try hexToBytes(testKeyXHex)
        let yBytes = try hexToBytes(testKeyYHex)
        var raw = Data([0x04])
        raw.append(xBytes)
        raw.append(yBytes)
        let attrs: [String: Any] = [
            String(kSecAttrKeyType): kSecAttrKeyTypeECSECPrimeRandom,
            String(kSecAttrKeyClass): kSecAttrKeyClassPublic,
            String(kSecAttrKeySizeInBits): 256
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(raw as CFData, attrs as CFDictionary, &error) else {
            throw NSError(domain: "DPoPTest",
                          code: -3,
                          userInfo: [NSLocalizedDescriptionKey:
                                     "SecKeyCreateWithData failed: \(String(describing: error?.takeRetainedValue()))"])
        }
        return key
    }

    private static func hexToBytes(_ hex: String) throws -> Data {
        guard hex.count % 2 == 0 else {
            throw NSError(domain: "DPoPTest", code: -4,
                          userInfo: [NSLocalizedDescriptionKey: "odd-length hex"])
        }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                throw NSError(domain: "DPoPTest", code: -5,
                              userInfo: [NSLocalizedDescriptionKey: "bad hex byte"])
            }
            data.append(byte)
            index = next
        }
        return data
    }

    // MARK: - Helpers

    private func decodeBase64UrlJSON(_ segment: String) throws -> [String: Any] {
        let data = try base64UrlDecode(segment)
        let obj = try JSONSerialization.jsonObject(with: data, options: [])
        return try XCTUnwrap(obj as? [String: Any])
    }

    private func base64UrlDecode(_ s: String) throws -> Data {
        var b64 = s.replacingOccurrences(of: "-", with: "+")
                   .replacingOccurrences(of: "_", with: "/")
        let pad = (4 - b64.count % 4) % 4
        b64 += String(repeating: "=", count: pad)
        guard let d = Data(base64Encoded: b64) else {
            throw NSError(domain: "DPoPTest", code: -1, userInfo: [NSLocalizedDescriptionKey: "bad base64url"])
        }
        return d
    }

    /// Convert a 64-byte raw R||S signature back into ASN.1 DER for `SecKeyVerifySignature`,
    /// which expects `ecdsaSignatureMessageX962SHA256` to receive DER.
    private func derEncodeRawECSignature(_ raw: Data) throws -> Data {
        guard raw.count == 64 else {
            throw NSError(domain: "DPoPTest", code: -2, userInfo: [NSLocalizedDescriptionKey: "raw signature must be 64 bytes"])
        }
        let r = raw.prefix(32)
        let s = raw.suffix(32)
        let rDER = derInteger(r)
        let sDER = derInteger(s)
        var seq = Data()
        seq.append(0x30)
        let inner = rDER + sDER
        seq.append(contentsOf: derLength(inner.count))
        seq.append(inner)
        return seq
    }

    private func derInteger(_ bytes: Data) -> Data {
        var b = Array(bytes)
        while b.count > 1 && b[0] == 0x00 && (b[1] & 0x80) == 0 { b.removeFirst() }
        if (b[0] & 0x80) != 0 { b.insert(0x00, at: 0) }
        var out = Data()
        out.append(0x02)
        out.append(contentsOf: derLength(b.count))
        out.append(contentsOf: b)
        return out
    }

    private func derLength(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
        return [UInt8(0x80 | bytes.count)] + bytes
    }

    // MARK: - Load-only key lookup (no silent mint-on-miss for bound credentials)

    /// Load-only lookup for a never-minted scope must report **confirmed absent** and must NOT
    /// generate a key as a side effect (the core of the fix: a bound credential whose key is gone
    /// must fail fast, not get a fresh server-unacceptable key).
    func test_givenNoKeyForScope_whenExistingKeyPair_thenAbsentAndDoesNotGenerate() throws {
        let scope = "loadonly-absent-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }

        guard case .absent = DPoPKeyStore.shared.existingKeyPair(forScope: scope) else {
            return XCTFail("expected .absent for a never-minted scope")
        }
        // Prove no key was minted as a side effect of the lookup.
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: scope),
                       "load-only lookup must never mint a key on a miss")
    }

    /// Empty scope is treated as confirmed-absent (an empty identifier must never resolve a key).
    func test_givenEmptyScope_whenExistingKeyPair_thenAbsent() {
        guard case .absent = DPoPKeyStore.shared.existingKeyPair(forScope: "") else {
            return XCTFail("empty scope must be .absent")
        }
    }

    /// When a key is present (bound at login), the load-only lookup returns it — happy path
    /// unchanged — and resolves to the same persistent key the generating API returns.
    func test_givenKeyForScope_whenExistingKeyPair_thenFoundAndMatchesPersistentKey() throws {
        let scope = "loadonly-found-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        let minted = try DPoPKeyStore.shared.keyPair(forScope: scope)

        guard case let .found(loaded) = DPoPKeyStore.shared.existingKeyPair(forScope: scope) else {
            return XCTFail("expected .found after a key was minted")
        }
        // Sign with the minted private key, verify with the loaded public key — same pair.
        let payload = "load-only".data(using: .utf8)!
        let sig = try Encryptor.signES256(payload, with: minted.privateKey)
        let der = try derEncodeRawECSignature(sig)
        var error: Unmanaged<CFError>?
        let ok = SecKeyVerifySignature(loaded.publicKey,
                                       .ecdsaSignatureMessageX962SHA256,
                                       payload as CFData,
                                       der as CFData,
                                       &error)
        XCTAssertTrue(ok, "load-only lookup must return the same persistent key that was bound")
    }

    /// A Keychain read that fails for a reason other than confirmed absence (e.g. device locked)
    /// must resolve to **indeterminate**, NOT absent — so the caller retries instead of destroying
    /// a potentially-valid session. Uses the test-only `ecKeyReader` seam to simulate the
    /// device-locked `OSStatus` that cannot be produced on a simulator.
    func test_givenKeychainReadThrows_whenExistingKeyPair_thenUnavailableNotAbsent() {
        let scope = "loadonly-indeterminate-\(UUID().uuidString)"
        let store = DPoPKeyStore.shared
        let prior = store.ecKeyReader
        defer {
            store.ecKeyReader = prior
            store.clearInMemoryCache()
            store.delete(forScope: scope)
        }
        // errSecInteractionNotAllowed (-25308) is the canonical device-locked status.
        struct LockedError: Error {}
        store.ecKeyReader = { _ in throw LockedError() }
        store.clearInMemoryCache() // force the cold path so the reader is consulted

        guard case .unavailable = store.existingKeyPair(forScope: scope) else {
            return XCTFail("a thrown Keychain error must map to .unavailable, never .absent")
        }
    }

    func test_givenRepeatedUnavailableLookup_whenExistingKeyPair_thenUsesShortLivedNegativeCache() {
        let scope = "loadonly-unavailable-cache-\(UUID().uuidString)"
        let store = DPoPKeyStore.shared
        let prior = store.ecKeyReader
        let priorClock = store.unavailableCacheClock
        defer {
            store.ecKeyReader = prior
            store.unavailableCacheClock = priorClock
            store.clearInMemoryCache()
            store.delete(forScope: scope)
        }
        struct LockedError: Error {}
        var readCount = 0
        var uptime: TimeInterval = 0
        store.unavailableCacheClock = { uptime }
        store.ecKeyReader = { _ in
            readCount += 1
            throw LockedError()
        }
        store.clearInMemoryCache()

        guard case .unavailable = store.existingKeyPair(forScope: scope) else {
            return XCTFail("the first read should report unavailable")
        }
        guard case .unavailable = store.existingKeyPair(forScope: scope) else {
            return XCTFail("a recent unavailable read should remain retryable")
        }
        XCTAssertEqual(readCount, 1, "the short-lived unavailable cache should avoid repeated Keychain I/O")

        uptime += 1.1
        guard case .unavailable = store.existingKeyPair(forScope: scope) else {
            return XCTFail("an expired unavailable cache entry should retry the Keychain read")
        }
        XCTAssertEqual(readCount, 2, "the cache must expire using monotonic uptime")
    }

    func test_givenStructurallyInvalidKeychainResult_whenExistingKeyPair_thenInvalidNotUnavailable() {
        let scope = "loadonly-invalid-\(UUID().uuidString)"
        let store = DPoPKeyStore.shared
        let prior = store.ecKeyReader
        defer {
            store.ecKeyReader = prior
            store.clearInMemoryCache()
            store.delete(forScope: scope)
        }
        store.ecKeyReader = { _ in throw KeyGenerator.KeyGeneratorError.invalidQueryResult }
        store.clearInMemoryCache()

        guard case .invalid = store.existingKeyPair(forScope: scope) else {
            return XCTFail("a structurally invalid Keychain result must not be treated as retryable")
        }
    }

    /// The Objective-C nullable wrapper (used by the dev-info display) returns the key when present
    /// and nil when absent — and, like the Swift form, never mints.
    func test_givenNoKey_whenExistingKeyPairObjc_thenNilAndDoesNotGenerate() throws {
        let scope = "loadonly-objc-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        XCTAssertNil(DPoPKeyStore.shared.existingKeyPairObjc(forScope: scope),
                     "dev-info load-only lookup must return nil when no key is bound")
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: scope),
                       "dev-info load-only lookup must not mint a key")

        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)
        XCTAssertNotNil(DPoPKeyStore.shared.existingKeyPairObjc(forScope: scope),
                        "dev-info load-only lookup must return the key once bound")
    }

    // MARK: - Decorate must be load-only for bound credentials (no silent mint-on-miss)

    /// The bug, locked in: a DPoP-bound credential (`tokenType == "DPoP"`) whose key is gone must
    /// make `decorate` **fail fast** with `boundKeyMissing` and must NOT mint a replacement key.
    /// Pre-fix, `decorate` called the generating `keyPair(forScope:)` and silently minted a
    /// server-unacceptable key (→ `DPoPCnfJkt miss match`).
    func test_givenDPoPBoundCredentialWithMissingKey_whenDecorate_thenThrowsBoundKeyMissingAndDoesNotMint() {
        let scope = "decorate-boundmissing-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        // No key minted for this scope, but the credential is explicitly DPoP-bound.
        let req = NSMutableURLRequest(url: tokenURL)
        req.httpMethod = "POST"

        XCTAssertThrowsError(try DPoPRequestDecorator.decorate(req, scope: scope, tokenType: "DPoP", accessToken: nil)) { error in
            XCTAssertEqual(error as? DPoPKeyStoreError, .boundKeyMissing,
                           "a bound credential with a confirmed-absent key must surface boundKeyMissing")
        }
        XCTAssertNil(req.value(forHTTPHeaderField: "DPoP"),
                     "no proof may be attached when the bound key is missing")
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: scope),
                       "decorate must NOT mint a key for a bound credential on a miss")
    }

    func test_givenDPoPBoundCredentialWithUnavailableKey_whenRefresh_thenCompletesTransientError() {
        let scope = "refresh-boundunavailable-\(UUID().uuidString)"
        let store = DPoPKeyStore.shared
        let priorReader = store.ecKeyReader
        defer {
            store.ecKeyReader = priorReader
            store.clearInMemoryCache()
            store.delete(forScope: scope)
        }
        struct LockedError: Error {}
        store.ecKeyReader = { _ in throw LockedError() }
        store.clearInMemoryCache()

        let endpointRequest = SFSDKOAuthTokenEndpointRequest()
        endpointRequest.clientID = "test-client-id"
        endpointRequest.refreshToken = "test-refresh-token"
        endpointRequest.redirectURI = "test://callback"
        endpointRequest.serverURL = tokenURL.deletingLastPathComponent().deletingLastPathComponent()
        endpointRequest.credentialsIdentifier = scope
        endpointRequest.tokenType = "DPoP"

        let completion = expectation(description: "transient refresh error")
        var refreshError: NSError?
        SFSDKOAuth2().accessToken(forRefresh: endpointRequest) { response in
            refreshError = response.error?.error as NSError?
            completion.fulfill()
        }
        wait(for: [completion], timeout: 2)

        guard let error = refreshError else {
            return XCTFail("refresh must complete with a transient error")
        }
        XCTAssertEqual(error.domain, kSFOAuthErrorDomain)
        XCTAssertEqual(error.code, kSFOAuthErrorRefreshFailed,
                       "An indeterminate Keychain read must remain a transient refresh failure")
    }

    func test_givenDPoPBoundCredentialWithStructurallyInvalidKey_whenRefresh_thenCompletesInvalidGrant() {
        let scope = "refresh-boundinvalid-\(UUID().uuidString)"
        let store = DPoPKeyStore.shared
        let priorReader = store.ecKeyReader
        let transportIdentifier = "refresh-boundinvalid-transport-\(UUID().uuidString)"
        defer {
            store.ecKeyReader = priorReader
            store.clearInMemoryCache()
            store.delete(forScope: scope)
            URLProtocol.unregisterClass(ScriptedURLProtocol.self)
            ScriptedURLProtocol.removeScripts(identifier: transportIdentifier)
        }
        store.ecKeyReader = { _ in throw KeyGenerator.KeyGeneratorError.invalidQueryResult }
        store.clearInMemoryCache()
        ScriptedURLProtocol.installScripts([], identifier: transportIdentifier)
        XCTAssertTrue(URLProtocol.registerClass(ScriptedURLProtocol.self))

        let endpointRequest = SFSDKOAuthTokenEndpointRequest()
        endpointRequest.clientID = "test-client-id"
        endpointRequest.refreshToken = "test-refresh-token"
        endpointRequest.redirectURI = "test://callback"
        endpointRequest.serverURL = tokenURL.deletingLastPathComponent().deletingLastPathComponent()
        endpointRequest.credentialsIdentifier = scope
        endpointRequest.tokenType = "DPoP"

        let completion = expectation(description: "terminal refresh error")
        var refreshError: NSError?
        SFSDKOAuth2().accessToken(forRefresh: endpointRequest) { response in
            refreshError = response.error?.error as NSError?
            completion.fulfill()
        }
        wait(for: [completion], timeout: 2)

        guard let error = refreshError else {
            return XCTFail("refresh must complete with an invalid-credentials error")
        }
        XCTAssertEqual(error.domain, kSFOAuthErrorDomain)
        XCTAssertEqual(error.code, kSFOAuthErrorInvalidGrant,
                        "A structurally invalid bound key must route through re-auth, not retry forever")
        XCTAssertEqual(ScriptedURLProtocol.requestCount(identifier: transportIdentifier), 0,
                       "A structurally invalid bound key must fail before creating a token request")
    }

    func test_givenDPoPBoundCredentialWithMissingKey_whenPrepareRestRequest_thenFailsLocally() {
        let scope = "rest-boundmissing-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }

        let credentials = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        credentials.accessToken = "dpop-access-token"
        credentials.tokenType = "DPoP"
        credentials.instanceUrl = URL(string: "https://example.salesforce.com")
        let account = UserAccount(credentials: credentials)
        let request = RestRequest(method: .GET, path: "/services/data/v60.0/sobjects/Account", queryParams: nil)

        XCTAssertNil(request.prepare(forSend: account),
                     "REST preparation must fail locally when the bound key is confirmed absent")
    }

    func test_givenDPoPBoundCredentialWithUnavailableKey_whenPrepareRestRequest_thenFailsLocally() {
        let scope = "rest-boundunavailable-\(UUID().uuidString)"
        let store = DPoPKeyStore.shared
        let priorReader = store.ecKeyReader
        defer {
            store.ecKeyReader = priorReader
            store.clearInMemoryCache()
            store.delete(forScope: scope)
        }
        struct LockedError: Error {}
        store.ecKeyReader = { _ in throw LockedError() }
        store.clearInMemoryCache()

        let credentials = OAuthCredentials(identifier: scope, clientId: "CLIENT_ID", encrypted: false)!
        credentials.accessToken = "dpop-access-token"
        credentials.tokenType = "DPoP"
        credentials.instanceUrl = URL(string: "https://example.salesforce.com")
        let account = UserAccount(credentials: credentials)
        let request = RestRequest(method: .GET, path: "/services/data/v60.0/sobjects/Account", queryParams: nil)

        XCTAssertNil(request.prepare(forSend: account),
                     "REST preparation must not send DPoP authorization without a proof when Keychain access is indeterminate")
    }

    private func withSigningFailure(onRetry: Bool,
                                    body: (String, () -> Void) throws -> Void) throws {
        let store = DPoPKeyStore.shared
        let scope = "signing-failure-\(UUID().uuidString)"
        let originalReader = store.ecKeyReader
        let pair = try store.keyPair(forScope: scope)
        let thumbprint = try DPoPProofBuilder.jwkThumbprint(publicKey: pair.publicKey)
        let identifier = "signing-transport-\(UUID().uuidString)"
        let networkIdentifiers = Set(Network.sharedInstanceIdentifiers()?.compactMap { $0 as? String } ?? [])
        let factory = try XCTUnwrap(class_getClassMethod(Network.self, NSSelectorFromString("sharedEphemeralInstanceWithIdentifier:")))
        let scriptedFactory = try XCTUnwrap(class_getClassMethod(Network.self, #selector(Network.signingTestNetwork(_:))))
        method_exchangeImplementations(factory, scriptedFactory)
        let failSigning = {
            store.clearInMemoryCache()
            store.ecKeyReader = { _ in pair.publicKey }
        }
        ScriptedURLProtocol.installScripts([
            .init(statusCode: onRetry ? 400 : 200,
                  headers: onRetry ? ["DPoP-Nonce": "signing-retry-nonce"] : nil,
                  body: Data((onRetry ? "{\"error\":\"use_dpop_nonce\"}" : "{}").utf8),
                  beforeResponse: onRetry ? failSigning : nil),
            .init(statusCode: 200, headers: nil, body: Data("{}".utf8))
        ], identifier: identifier)
        defer {
            method_exchangeImplementations(factory, scriptedFactory)
            Set(Network.sharedInstanceIdentifiers()?.compactMap { $0 as? String } ?? [])
                .subtracting(networkIdentifiers)
                .forEach { Network.removeSharedInstance(forIdentifier: $0) }
            ScriptedURLProtocol.removeScripts(identifier: identifier)
            store.ecKeyReader = originalReader
            store.clearInMemoryCache()
            store.delete(forScope: scope)
            DPoPNonceCache.shared.clear(forScope: scope)
        }
        if !onRetry { failSigning() }
        try body(scope, {
            XCTAssertEqual(ScriptedURLProtocol.requestCount(identifier: identifier), onRetry ? 1 : 0,
                           "A failed proof must not create an unsigned initial request or retry")
            for request in ScriptedURLProtocol.capturedRequests(identifier: identifier) {
                XCTAssertNotNil(request.value(forHTTPHeaderField: "DPoP"))
            }
        })
        store.ecKeyReader = originalReader
        store.clearInMemoryCache()
        guard case .found(let retained) = store.existingKeyPair(forScope: scope) else {
            return XCTFail("A signing failure must retain the original bound key")
        }
        XCTAssertEqual(try DPoPProofBuilder.jwkThumbprint(publicKey: retained.publicKey), thumbprint)
    }

    private func assertSigningFailure(_ error: NSError?, file: StaticString = #filePath, line: UInt = #line) {
        let expected = DPoPProofBuilderError.signingFailed as NSError
        let original = error?.userInfo[NSUnderlyingErrorKey] as? NSError ?? error
        XCTAssertEqual(original?.domain, expected.domain, file: file, line: line)
        XCTAssertEqual(original?.code, expected.code, file: file, line: line)
    }

    func test_givenSigningFailure_whenTokenRequestStartsOrRetries_thenNoUnsignedRequestOrKeyReplacement() throws {
        for approvalCode in [false, true] {
            for onRetry in [false, true] {
                try withSigningFailure(onRetry: onRetry) { scope, assertTransport in
                    let request = SFSDKOAuthTokenEndpointRequest()
                    request.clientID = "signing-test-client"
                    request.redirectURI = "signing-test://callback"
                    request.serverURL = try XCTUnwrap(URL(string: "https://signing.example.invalid"))
                    request.refreshToken = "signing-test-refresh"
                    request.approvalCode = "signing-test-code"
                    request.credentialsIdentifier = scope
                    request.tokenType = "DPoP"
                    let completed = expectation(description: "Token proof failure")
                    var receivedError: NSError?
                    let completion: (SFSDKOAuthTokenEndpointResponse?) -> Void = { response in
                        receivedError = response?.error?.error as NSError?
                        completed.fulfill()
                    }
                    let client = SFSDKOAuth2()
                    if approvalCode {
                        client.accessToken(forApprovalCode: request, completion: completion)
                    } else {
                        client.accessToken(forRefresh: request, completion: completion)
                    }
                    withExtendedLifetime(client) { wait(for: [completed], timeout: 2) }
                    assertSigningFailure(receivedError)
                    XCTAssertEqual(receivedError?.domain, kSFOAuthErrorDomain)
                    XCTAssertEqual(receivedError?.code, kSFOAuthErrorRefreshFailed)
                    assertTransport()
                    XCTAssertEqual(request.refreshToken, "signing-test-refresh")
                }
            }
        }
    }

    func test_givenSigningFailure_whenJWTStartsOrRetries_thenNoUnsignedRequestOrKeyReplacement() throws {
        for onRetry in [false, true] {
            try withSigningFailure(onRetry: onRetry) { scope, assertTransport in
                let credentials = try XCTUnwrap(OAuthCredentials(identifier: scope, clientId: "signing-test", encrypted: false))
                credentials.domain = "signing.example.invalid"
                credentials.tokenType = "DPoP"
                credentials.jwt = "signing-test-jwt"
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [ScriptedURLProtocol.self]
                let session = URLSession(configuration: configuration)
                defer { session.invalidateAndCancel() }
                let coordinator = SigningFailureOAuthCoordinator(credentials: credentials)
                coordinator.testSession = session
                let completed = expectation(description: "JWT proof failure")
                var receivedError: NSError?
                coordinator.swapJWT { _, _, error in
                    receivedError = error as NSError?
                    completed.fulfill()
                }
                wait(for: [completed], timeout: 2)
                assertSigningFailure(receivedError)
                assertTransport()
            }
        }
    }

    func test_givenSigningFailure_whenRESTStartsOrRetries_thenNoUnsignedRequestOrAccountLogout() throws {
        let logout = try XCTUnwrap(class_getInstanceMethod(UserAccountManager.self, NSSelectorFromString("logoutUser:reason:")))
        let observeLogout = try XCTUnwrap(class_getInstanceMethod(UserAccountManager.self, #selector(UserAccountManager.signingTestLogoutUser(_:reason:))))
        method_exchangeImplementations(logout, observeLogout)
        defer { method_exchangeImplementations(logout, observeLogout) }
        for onRetry in [false, true] {
            SigningFailureLogout.attempts = 0
            try withSigningFailure(onRetry: onRetry) { scope, assertTransport in
                let credentials = try XCTUnwrap(OAuthCredentials(identifier: scope, clientId: "signing-test", encrypted: false))
                credentials.accessToken = "signing-test-access"
                credentials.refreshToken = "signing-test-refresh"
                credentials.tokenType = "DPoP"
                credentials.instanceUrl = URL(string: "https://signing.example.invalid")
                credentials.userId = scope
                credentials.organizationId = "signing-org"
                let account = UserAccount(credentials: credentials)
                let manager = UserAccountManager.shared
                let originalUser = manager.currentUserAccount
                try manager.upsert(account)
                manager.currentUserAccount = account
                let api = try XCTUnwrap(RestClient.restClient(for: account))
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [ScriptedURLProtocol.self]
                Network.setSessionConfiguration(configuration, identifier: NetworkEphemeralInstanceIdentifier)
                defer {
                    api.cancelAllRequests()
                    RestClient.removeSharedInstance(withUser: account)
                    Network.removeSharedEphemeralInstance()
                    XCTAssertNoThrow(try manager.delete(account))
                    manager.currentUserAccount = originalUser
                }
                let request = RestRequest(method: .GET, path: "/services/data/v66.0", queryParams: nil)
                let completed = expectation(description: "REST proof failure")
                var receivedError: NSError?
                api.sendRequest(request, failureBlock: { _, error, _ in
                    receivedError = error as NSError?
                    completed.fulfill()
                }, successBlock: { _, _ in
                    XCTFail("An unsigned request must not succeed")
                    completed.fulfill()
                })
                wait(for: [completed], timeout: 2)
                let drained = expectation(description: "Queued logout decision drained")
                DispatchQueue.main.async { DispatchQueue.main.async { drained.fulfill() } }
                wait(for: [drained], timeout: 2)
                assertSigningFailure(receivedError)
                assertTransport()
                XCTAssertTrue(manager.currentUserAccount === account)
                XCTAssertTrue(manager.userAccounts()?.contains { $0 === account } == true)
                XCTAssertEqual(SigningFailureLogout.attempts, 0)
                XCTAssertEqual(credentials.accessToken, "signing-test-access")
                XCTAssertEqual(credentials.refreshToken, "signing-test-refresh")
            }
        }
    }

    /// Binding is unaffected: the generating API still mints on first use at `/authorize` and
    /// native login. Guards against over-restricting the fix.
    func test_givenBindingPath_whenKeyPairForScope_thenGeneratesKey() throws {
        let scope = "binding-still-mints-\(UUID().uuidString)"
        defer { DPoPKeyStore.shared.delete(forScope: scope) }
        XCTAssertFalse(DPoPKeyStore.shared.hasKeyPair(forScope: scope))
        _ = try DPoPKeyStore.shared.keyPair(forScope: scope)
        XCTAssertTrue(DPoPKeyStore.shared.hasKeyPair(forScope: scope),
                      "binding path must still mint on first use")
    }
}

private final class SigningFailureOAuthCoordinator: SFOAuthCoordinator {
    var testSession: URLSession?
    override var session: URLSession? { testSession }
}

private enum SigningFailureLogout {
    static var attempts = 0
}

private extension UserAccountManager {
    @objc func signingTestLogoutUser(_ user: UserAccount, reason: SFLogoutReason) {
        SigningFailureLogout.attempts += 1
    }
}

private extension Network {
    @objc class func signingTestNetwork(_ identifier: String) -> Network {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedURLProtocol.self]
        Network.setSessionConfiguration(configuration, identifier: identifier)
        return signingTestNetwork(identifier)
    }
}

// MARK: - Log capture support

/// Thread-safe accumulator for log lines emitted during a test.
private final class RecordingLogReceiver: NSObject, SalesforceLogReceiver {
    private let lock = NSLock()
    private var lines: [String] = []

    func receive(level: SalesforceLogger.Level,
                 cls: AnyClass,
                 component: String,
                 message: String) {
        lock.lock()
        lines.append("[\(component)] \(NSStringFromClass(cls)): \(message)")
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

private final class RecordingLogReceiverFactory: NSObject, SalesforceLogReceiverFactory {
    private let receiver: RecordingLogReceiver
    init(receiver: RecordingLogReceiver) { self.receiver = receiver }
    func create(componentName: String) -> SalesforceLogReceiver { receiver }
}

/// Discards everything; used to detach the recorder after the test runs.
private final class NoOpLogReceiverFactory: NSObject, SalesforceLogReceiverFactory {
    private let sink = NoOpLogReceiver()
    func create(componentName: String) -> SalesforceLogReceiver { sink }
}

private final class NoOpLogReceiver: NSObject, SalesforceLogReceiver {
    func receive(level: SalesforceLogger.Level,
                 cls: AnyClass,
                 component: String,
                 message: String) {}
}

// MARK: - ScriptedURLProtocol

/// `URLProtocol` subclass that delivers a queue of canned responses keyed by
/// per-test identifier. Each test installs its own script list and pulls results
/// off the head as requests arrive. Captures the outbound `URLRequest`s so the
/// test can assert on retry-time `DPoP` proofs (nonce claim, fresh `jti`, etc.).
final class ScriptedURLProtocol: URLProtocol {

    struct ScriptedResponse {
        let statusCode: Int
        let headers: [String: String]?
        let body: Data?
        var beforeResponse: (() -> Void)? = nil
    }

    private static let lock = NSLock()
    private static var scripts: [String: [ScriptedResponse]] = [:]
    private static var captured: [String: [URLRequest]] = [:]
    private static var counts: [String: Int] = [:]

    static func installScripts(_ list: [ScriptedResponse], identifier: String) {
        lock.lock(); defer { lock.unlock() }
        scripts[identifier] = list
        captured[identifier] = []
        counts[identifier] = 0
    }

    static func removeScripts(identifier: String) {
        lock.lock(); defer { lock.unlock() }
        scripts.removeValue(forKey: identifier)
        captured.removeValue(forKey: identifier)
        counts.removeValue(forKey: identifier)
    }

    static func requestCount(identifier: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return counts[identifier] ?? 0
    }

    static func capturedRequests(identifier: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return captured[identifier] ?? []
    }

    private static func resolveIdentifier(for request: URLRequest) -> String? {
        // The URL session is per-identifier; we tag the protocol by inspecting the
        // currently-installed scripts. With one script set per test, the lookup is
        // unambiguous. If a test's URLs clash with another, the test isolates by
        // creating a per-test SFNetwork instance which has its own session.
        lock.lock(); defer { lock.unlock() }
        // Find the identifier whose script list still has unconsumed entries OR
        // is the only one installed. In practice tests run isolated and only one
        // identifier is in flight per session, so first key wins.
        return scripts.keys.first
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canInit(with task: URLSessionTask) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let req = self.request
        let id: String? = ScriptedURLProtocol.lock.withLock {
            ScriptedURLProtocol.scripts.keys.first
        }
        guard let identifier = id else {
            client?.urlProtocol(self,
                                didFailWithError: NSError(domain: "ScriptedURLProtocol",
                                                          code: -1,
                                                          userInfo: [NSLocalizedDescriptionKey: "no scripts installed"]))
            return
        }

        let response: ScriptedResponse?
        ScriptedURLProtocol.lock.lock()
        var list = ScriptedURLProtocol.scripts[identifier] ?? []
        ScriptedURLProtocol.captured[identifier, default: []].append(req)
        ScriptedURLProtocol.counts[identifier, default: 0] += 1
        if list.isEmpty {
            response = nil
        } else {
            response = list.removeFirst()
            ScriptedURLProtocol.scripts[identifier] = list
        }
        ScriptedURLProtocol.lock.unlock()

        guard let resp = response else {
            client?.urlProtocol(self,
                                didFailWithError: NSError(domain: "ScriptedURLProtocol",
                                                          code: -2,
                                                          userInfo: [NSLocalizedDescriptionKey: "ran out of scripted responses"]))
            return
        }
        resp.beforeResponse?()

        let url = req.url ?? URL(string: "https://example.invalid")!
        let httpResponse = HTTPURLResponse(url: url,
                                           statusCode: resp.statusCode,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: resp.headers)!
        client?.urlProtocol(self,
                            didReceive: httpResponse,
                            cacheStoragePolicy: .notAllowed)
        if let body = resp.body {
            client?.urlProtocol(self, didLoad: body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        // No async work to cancel.
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        self.lock(); defer { self.unlock() }
        return body()
    }
}
