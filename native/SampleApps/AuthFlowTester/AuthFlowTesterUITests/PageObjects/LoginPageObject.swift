/*
 LoginPageObject.swift
 AuthFlowTesterUITests
 
 Copyright (c) 2025-present, salesforce.com, inc. All rights reserved.
 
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

import Foundation
import XCTest
import SalesforceSDKCore

/// Page object for interacting with the Salesforce login screen during UI tests.
/// Provides methods to configure login servers, login options and perform user authentication.
class LoginPageObject {
    let app: XCUIApplication

    init(testApp: XCUIApplication) {
        app = testApp
    }
    
    func isShowing() -> Bool {
        return loginNavigationBar().waitForExistence(timeout: UITestTimeouts.network)
    }

    /// Waits for any stable unauthenticated surface. Forced advanced authentication presents
    /// the system browser instead of the legacy in-app "Log In" navigation controller.
    func waitForLoggedOut() -> Bool {
        let salesforceLoginTitle = app.staticTexts["Salesforce login"].firstMatch
        let predicate = NSPredicate { [weak self] _, _ in
            guard let self else { return false }
            return self.loginNavigationBar().exists ||
                self.advancedAuthCloseButton().exists ||
                salesforceLoginTitle.exists
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app)
        return XCTWaiter.wait(for: [expectation], timeout: UITestTimeouts.network) == .completed
    }
    
    func hasFilledUsernameField(username: String) -> Bool {
        return app.staticTexts[username].waitForExistence(timeout: UITestTimeouts.long)
    }
    
    func isShowingAdvancedAuth() -> Bool {
        return advancedAuthCloseButton().waitForExistence(timeout: UITestTimeouts.short)
    }
    
    func isShowingInvalidClientIdError() -> Bool {
        return invalidClientIdText().waitForExistence(timeout: UITestTimeouts.long)
    }

    func isShowingUnexpectedOauthError() -> Bool {
        return unexpectedOauthErrorText().waitForExistence(timeout: UITestTimeouts.long)
    }
    
    /// Returns to the login host list ("Change Server") — the landing screen under forced
    /// advanced authentication and the screen from which the login host and login options are
    /// configured.
    ///
    /// - If already on the host list, does nothing.
    /// - When `expectingBrowser` is true (forced advanced auth, the default), the external browser
    ///   (`ASWebAuthenticationSession`) is showing; cancelling it makes the SDK present the host
    ///   list (`oauthCoordinatorDidCancelBrowserAuthentication:`).
    /// - When `expectingBrowser` is false (flag imported OFF), the legacy in-app WebView is
    ///   showing; open the host list from its Settings gear → "Change Server".
    ///
    /// - Parameter expectingBrowser: whether the external browser (rather than the in-app WebView)
    ///   is the surface currently showing. Defaults to `true` since advanced auth is forced on by
    ///   default. Callers that have imported `forceAdvancedAuthentication = false` pass `false`.
    func returnToHostList(expectingBrowser: Bool = true) -> Void {
        let hostList = changeServerNavigationBar()
        let deadline = Date().addingTimeInterval(UITestTimeouts.short + 2 * UITestTimeouts.network)
        // Keep watching both surfaces so a delayed browser can still be cancelled.
        let surfaceReady = NSPredicate { [weak self] _, _ in
            guard let self else { return false }
            return hostList.exists || (expectingBrowser
                ? self.advancedAuthCloseButton().exists
                : self.loginNavigationBar().exists)
        }
        let expectation = XCTNSPredicateExpectation(predicate: surfaceReady, object: app)
        guard XCTWaiter.wait(for: [expectation], timeout: max(0, deadline.timeIntervalSinceNow)) == .completed else {
            XCTFail("Neither the login host list nor the expected login surface appeared")
            return
        }
        if hostList.exists {
            return
        }

        if (expectingBrowser) {
            // Forced advanced auth: cancelling the browser lands on the host list.
            tap(advancedAuthCloseButton())
        } else {
            // Legacy WebView (flag OFF): reach the host list via the Settings gear.
            tap(settingsButton())
            tap(changeServerButton())
        }

        XCTAssertTrue(
            hostList.waitForExistence(timeout: max(0, deadline.timeIntervalSinceNow)),
            "Login host list did not appear after leaving the login surface"
        )
    }

    /// Selects (or adds) the given login host. Assumes the host list ("Change Server") is already
    /// showing — call `returnToHostList()` first. `displayName` is used for a preconfigured server
    /// whose user-visible label differs from its address. Selecting or adding a host causes the SDK
    /// to restart authentication (relaunching the browser under forced advanced auth, or reloading
    /// the in-app WebView when the flag is off).
    func configureLoginHost(host: String, displayName: String? = nil) -> Void {
        let hostRowName = displayName ?? host
        if (hasHost(host: hostRowName)) {
            // Select host if it exists already
            tap(hostRow(host: hostRowName))
        } else {
            // Add host if it does not exist
            tap(addConnectionButton())
            setTextField(hostInputField(), value: host)
            tap(doneOnAddConnectionButton())
        }
    }
    
    /// Enters credentials on the active login surface.
    ///
    /// - Parameter advancedAuth: when true the surface is the external browser
    ///   (`ASWebAuthenticationSession`) — the default under forced advanced auth — where fields are
    ///   submitted by pressing return. When false the surface is the in-app WebView, where the
    ///   on-page "Log In" button is tapped instead. Defaults to `true` to match the SDK's default of
    ///   forcing advanced authentication.
    func performLogin(username: String, password: String, advancedAuth: Bool = true) {
        waitForLoginFormReady()
        setTextField(usernameField(), value: username)
        if advancedAuth {
            // Login forms come in two shapes: a two-step reveal (regular/DPoP/RTR hosts), where
            // the password field doesn't exist until Return is pressed on the username field, and
            // a single-page form (e.g. a community/Experience Cloud site), where both fields are
            // already present. Pressing Return on the username field of a single-page form makes
            // some of those hosts re-validate and rearrange the form, which raced with the
            // password field gaining focus right after and intermittently left it unable to
            // receive typed text — so detect the shape and only press Return there when needed.
            if passwordField().waitForExistence(timeout: UITestTimeouts.short) {
                // Single-page form: the field already exists. Tap it directly, then re-query it
                // fresh before typing (the tap above may have triggered a layout pass, so the
                // node the query resolves to isn't assumed to be the same one from before the
                // tap), and submit from the password field itself.
                tap(passwordField())
                passwordField().typeText(password)
                passwordField().typeText(XCUIKeyboardKey.return.rawValue)
            } else {
                // Two-step reveal: Return on the username field is what reveals the password
                // field.
                usernameField().typeText(XCUIKeyboardKey.return.rawValue)
                setTextField(passwordField(), value: password)
                passwordField().typeText(XCUIKeyboardKey.return.rawValue)
            }
        } else {
            dismissKeyboardAfterTyping()
            // Same two shapes as above: a single-page form (e.g. a community/Experience Cloud
            // site) already shows the password field, so tapping "Log In" now would submit an
            // empty password. Fill it first in that case; otherwise keep the two-step flow.
            if passwordField().waitForExistence(timeout: UITestTimeouts.short) {
                setTextField(passwordField(), value: password)
                dismissKeyboardAfterTyping()
                tap(loginButton(), timeout: UITestTimeouts.network)
            } else {
                tap(loginButton(), timeout: UITestTimeouts.network)
                setTextField(passwordField(), value: password)
                dismissKeyboardAfterTyping()
                tap(loginButton(), timeout: UITestTimeouts.network)
            }
        }
        // Some login hosts (e.g. a community/Experience Cloud site) add an extra SSO redirect
        // hop before the "Allow Access?" consent screen renders, so keep waiting for it up to the
        // network timeout — but stop as soon as the app's main screen is back, since the consent
        // screen is skipped when the user has already approved the app.
        tapAllowIfShown(timeout: UITestTimeouts.network)
    }

    /// Performs login via the "Login for Admin" flow.
    /// Taps Settings → "Login for Admin" which triggers ASWebAuthenticationSession (native browser),
    /// then completes authentication in the browser.
    func performLoginForAdmin(username: String, password: String) {
        tap(settingsButton())
        tap(loginForAdminButton())

        // Wait for ASWebAuthenticationSession browser to appear
        let topBar = app.otherElements["TopBrowserBar"]
        _ = topBar.waitForExistence(timeout: UITestTimeouts.long)

        performLogin(username: username, password: password, advancedAuth: true)
    }

    func performWelcomeLogin(password: String, advancedAuth: Bool = false) {
        tap(loginButton(), timeout: UITestTimeouts.network)
        setTextField(passwordField(), value: password)
        if advancedAuth {
            passwordField().typeText(XCUIKeyboardKey.return.rawValue)
        } else {
            dismissKeyboardAfterTyping()
            tap(loginButton(), timeout: UITestTimeouts.network)
        }
        tapAllowIfShown(timeout: UITestTimeouts.network)
    }
    
    func configureLoginOptions(
        staticAppConfig: AppConfig?,
        staticScopes: String,
        dynamicAppConfig: AppConfig?,
        dynamicScopes: String,
        useWebServerFlow: Bool,
        useHybridFlow: Bool,
        forceAdvancedAuthentication: Bool? = nil,
        discoveryLoginHost: String,
        discoveryUsername: String,
        useDPoP: Bool = false
    ) -> Void {
        // Options are available on both login surfaces. Keep the legacy WebView
        // out of its host picker when an added account retains legacy mode.
        let deadline = Date().addingTimeInterval(UITestTimeouts.short + 2 * UITestTimeouts.network)
        let optionsAccessible = NSPredicate { [weak self] _, _ in
            guard let self else { return false }
            return self.advancedAuthCloseButton().exists || self.settingsButton().isHittable
        }
        let expectation = XCTNSPredicateExpectation(predicate: optionsAccessible, object: app)
        guard XCTWaiter.wait(for: [expectation], timeout: max(0, deadline.timeIntervalSinceNow)) == .completed else {
            XCTFail("Login settings or browser did not appear")
            return
        }
        if advancedAuthCloseButton().exists {
            tap(advancedAuthCloseButton(), timeout: max(0, deadline.timeIntervalSinceNow))
            XCTAssertTrue(
                changeServerNavigationBar().waitForExistence(timeout: max(0, deadline.timeIntervalSinceNow)),
                "Login host list did not appear after cancelling browser authentication"
            )
        }
        tap(settingsButton(), timeout: max(0, deadline.timeIntervalSinceNow))
        tap(loginOptionsButton())
        let loginOptionsPage = LoginOptionsPageObject(testApp: app)
        loginOptionsPage.configure(
            staticAppConfig: staticAppConfig,
            staticScopes: staticScopes,
            dynamicAppConfig: dynamicAppConfig,
            dynamicScopes: dynamicScopes,
            useWebServerFlow: useWebServerFlow,
            useHybridFlow: useHybridFlow,
            forceAdvancedAuthentication: forceAdvancedAuthentication,
            discoveryLoginHost: discoveryLoginHost,
            discoveryUsername: discoveryUsername,
            useDPoP: useDPoP
        )
    }

    // MARK: - Presentation Probes

    /// True when the external browser (`ASWebAuthenticationSession`) login surface is showing,
    /// detected by the SDK's browser chrome ("TopBrowserBar"). For the positive assertion keep the
    /// default (`long`) timeout, since selecting a host relaunches the browser and it takes a moment
    /// to appear; for the negative "no external browser" assertion pass `short`.
    func isShowingBrowserLogin(timeout: TimeInterval = UITestTimeouts.long) -> Bool {
        return advancedAuthCloseButton().waitForExistence(timeout: timeout)
    }

    /// True when the legacy in-app WebView login form is showing, detected by the username text
    /// field inside the web content. Non-asserting sibling of `waitForLoginFormReady()`. Pass a
    /// short timeout for the negative "no in-app WebView" assertion; keep the network default for
    /// the positive case, which must wait for the real login page to load.
    func isShowingInAppLoginForm(timeout: TimeInterval = UITestTimeouts.network) -> Bool {
        return app.webViews.webViews.webViews.textFields.firstMatch.waitForExistence(timeout: timeout)
    }

    /// True when the in-app login view controller (`SFLoginViewController`) is showing, detected
    /// by its "Log In" navigation bar title. This appears as soon as the view controller is
    /// presented — before the WKWebView has loaded the login page — so it is faster and more
    /// reliable than `isShowingInAppLoginForm()` for asserting that the SDK chose the in-app
    /// WebView modality rather than the external browser. Pass `UITestTimeouts.short` for the
    /// negative assertion (not showing).
    func isShowingLoginViewController(timeout: TimeInterval = UITestTimeouts.long) -> Bool {
        return loginNavigationBar().waitForExistence(timeout: timeout)
    }

    /// True when the Settings gear is present on the current login nav bar. Under forced advanced
    /// auth the gear lives on the host list; on the legacy path it lives on the in-app WebView
    /// ("Log In"). Both expose the same accessibility identifier "settings".
    func isShowingSettingsGear() -> Bool {
        return settingsButton().waitForExistence(timeout: UITestTimeouts.long)
    }

    /// Opens the Login Options screen from the Settings gear (gear → "Login Options").
    func openLoginOptions() {
        tap(settingsButton())
        tap(loginOptionsButton())
    }

    /// True when the Authentication Flow Types dev screen — the harness's own flag-driving surface —
    /// is showing, identified by its title and the force-advanced-auth toggle.
    func isShowingAuthFlowTypesView() -> Bool {
        let title = SFSDKResourceUtils.localizedString("LOGIN_OPTIONS_AUTH_FLOW_TYPES_TITLE")
        let titleShown = app.staticTexts[title].waitForExistence(timeout: UITestTimeouts.long)
        let toggleShown = forceAdvancedAuthToggle().waitForExistence(timeout: UITestTimeouts.short)
        return titleShown && toggleShown
    }

    /// True when an accessible back control is present on the current login nav bar — the host list
    /// under forced advanced auth (surfaced by the browser-cancel path) or the in-app WebView. Both
    /// screens use the same image-only `globalheader-back-arrow` bar button, which carries no
    /// accessibility identifier, so it is matched positionally as the leftmost nav-bar button and
    /// disambiguated from the Cancel button (pre-fix left item) and the gear.
    func isShowingBackButton() -> Bool {
        let button = backButton()
        guard button.waitForExistence(timeout: UITestTimeouts.long), button.isHittable else {
            return false
        }
        return button.label != "Cancel" && button.identifier != "settings"
    }

    /// Taps the nav-bar back control (see `isShowingBackButton()`), which stops the in-flight
    /// authentication and returns to the existing account list without completing login.
    func tapBackButton() {
        tap(backButton())
    }

    // MARK: - Login Form Readiness

    /// Waits for the login form (external browser or in-app WKWebView) to be fully loaded and
    /// interactive. After a login host change or an auth restart the surface navigates to a new
    /// URL and the form elements are not immediately available. This waits for the username text
    /// field inside the web content to appear, which signals the login form has fully rendered.
    private func waitForLoginFormReady() {
        // Some login hosts (e.g. a community/Experience Cloud site) route through an extra SSO
        // redirect before the login form renders, so give it more room than the network timeout
        // allows for the common single-hop case.
        let webViewTextField = app.webViews.webViews.webViews.textFields.firstMatch
        let formReadyTimeout = UITestTimeouts.network * 2
        let formReady = webViewTextField.waitForExistence(timeout: formReadyTimeout)
        XCTAssertTrue(formReady, "Login form did not load within \(formReadyTimeout)s — WebView may not have finished loading the login page")
    }

    // MARK: - UI Element Accessors

    private func loginNavigationBar() -> XCUIElement {
        return app.navigationBars["Log In"]
    }
    
    /// The Settings gear. Both the in-app WebView screen (`SFLoginViewController`, nav bar "Log In")
    /// and the forced-advanced-auth host list (`SFSDKLoginHostListViewController`, nav bar
    /// "Change Server") expose it with the same accessibility identifier "settings", so matching by
    /// identifier across nav bars finds whichever screen is currently showing. The menu contents
    /// differ per screen (the host-list gear exposes only "Login Options"; the WebView gear also
    /// exposes Change Server / Clear Cookies / Reload / "Login for Admin").
    private func settingsButton() -> XCUIElement {
        return app.navigationBars.buttons["settings"]
    }
    
    private func changeServerButton() -> XCUIElement {
        return app.buttons["Change Server"]
    }
    
    private func loginOptionsButton() -> XCUIElement {
        return app.buttons["Login Options"]
    }

    private func loginForAdminButton() -> XCUIElement {
        return app.buttons["Login for Admin"]
    }

    /// The force-advanced-auth toggle on the Authentication Flow Types dev screen. Used only to
    /// confirm that screen is showing after opening Login Options — not to drive the flag (the
    /// harness imports the flag via `AuthFlowTypesPageObject`).
    private func forceAdvancedAuthToggle() -> XCUIElement {
        return app.switches["forceAdvancedAuthToggle"]
    }

    /// The image-only back control on the current login nav bar. Both the host list
    /// (`SFSDKLoginHostListViewController`, forced advanced auth) and the in-app WebView
    /// (`SFLoginViewController`, flag off) render it from `globalheader-back-arrow` with no
    /// accessibility identifier, so it is matched positionally as the leftmost nav-bar button.
    /// Callers must disambiguate it from the pre-fix Cancel button and the gear (see
    /// `isShowingBackButton()`).
    private func backButton() -> XCUIElement {
        return app.navigationBars.buttons.element(boundBy: 0)
    }

    private func changeServerNavigationBar() -> XCUIElement {
        return app.navigationBars["Change Server"]
    }
    
    private func addConnectionButton() -> XCUIElement {
        return changeServerNavigationBar().buttons["Add"]
    }
    
    private func addConnectionNavigationBar() -> XCUIElement {
        return app.navigationBars["Add Connection"]
    }
    
    private func hostInputField() -> XCUIElement {
        return app.textFields["addconn_hostInput"]
    }
    
    private func doneOnAddConnectionButton() -> XCUIElement {
        return addConnectionNavigationBar().buttons["Done"]
    }
    
    private func hostRow(host: String) -> XCUIElement {
        return app.staticTexts[host].firstMatch
    }
    
    /// Dismisses the keyboard after typing in a field. Tries the toolbar "Done" button first;
    /// if not found (e.g. on some simulators it is exposed as a Key, not Button), taps the
    /// password label or username label to dismiss.
    private func dismissKeyboardAfterTyping() {
        if !tapIfPresent(toolbarDoneButton()) {
            let passwordLabel = passwordFieldLabel()
            if passwordLabel.exists {
                passwordLabel.tap()
            } else {
                tap(usernameFieldLabel())
            }
        }
    }

    private func toolbarDoneButton() -> XCUIElement {
        return app.toolbars["Toolbar"].buttons["Done"]
    }
    
    private func invalidClientIdText() -> XCUIElement {
        return app.staticTexts["error=invalid_client_id&error_description=client%20identifier%20invalid"]
    }
    
    private func unexpectedOauthErrorText() -> XCUIElement {
        return app.staticTexts["OAUTH_APPROVAL_ERROR_GENERIC : An unexpected error has occurred during authentication. Please try again."]
    }

    private func usernameFieldLabel() -> XCUIElement {
        return app.staticTexts["Username"]
    }
    
    private func usernameField() -> XCUIElement {
        return app.descendants(matching: .textField).element
    }
    
    private func passwordFieldLabel() -> XCUIElement {
        return app.staticTexts["Password"]
    }
    
    private func passwordField() -> XCUIElement {
        return app.descendants(matching: .secureTextField).element
    }
    
    private func loginButton() -> XCUIElement {
        // Case-insensitive: some login hosts (e.g. a community/Experience Cloud site) render the
        // button label as "Log in" rather than "Log In".
        let buttons = app.webViews.webViews.webViews.buttons
        let predicate = NSPredicate(format: "label ==[c] 'Log In'")
        return buttons.matching(predicate).firstMatch
    }
    
    /// Taps the "Allow Access?" button if it appears. Returns early once the login has finished
    /// (consent skipped), instead of waiting out the full timeout. Login is finished when the
    /// app's main screen is in the foreground and no login web view or browser is showing; the
    /// main screen's navigation bar alone is not enough, since an add-user login keeps the previous
    /// user's screen in the hierarchy behind the login. The condition has to hold on two
    /// consecutive polls, so a pause between two redirects is not mistaken for the end.
    private func tapAllowIfShown(timeout: TimeInterval) {
        let allow = allowButton()
        let mainScreen = app.navigationBars["AuthFlowTester"]
        let loginSurfaces = [app.webViews.firstMatch, app.otherElements["TopBrowserBar"]]
        let deadline = Date().addingTimeInterval(timeout)
        var finishedPolls = 0
        while Date() < deadline {
            if allow.waitForExistence(timeout: 1) {
                allow.tap()
                return
            }
            let finished = mainScreen.isHittable && !loginSurfaces.contains { $0.exists }
            finishedPolls = finished ? finishedPolls + 1 : 0
            if finishedPolls >= 2 {
                return
            }
        }
    }

    private func allowButton() -> XCUIElement {
        let buttons = app.webViews.webViews.webViews.buttons
        let predicate = NSPredicate(format: "label CONTAINS[c] 'Allow'")
        return buttons.matching(predicate).firstMatch
    }

    private func advancedAuthCloseButton() -> XCUIElement {
        let topBar = app.otherElements["TopBrowserBar"]
        let closeButton = topBar.buttons["Close"]
        if closeButton.exists {
            return closeButton
        }
        // Earlier iOS versions use "Cancel"
        return topBar.buttons["Cancel"]
    }
    
    // MARK: - Actions
    
    private func tap(_ element: XCUIElement, timeout: TimeInterval = UITestTimeouts.long, file: StaticString = #file, line: UInt = #line) {
        let exists = element.waitForExistence(timeout: timeout)
        XCTAssertTrue(exists, "Element \(element.debugDescription) did not appear within \(timeout)s", file: file, line: line)
        element.tap()
    }

    @discardableResult
    private func tapIfPresent(_ element: XCUIElement, timeout: TimeInterval = UITestTimeouts.long) -> Bool {
        if element.waitForExistence(timeout: timeout) {
            element.tap()
            return true
        }
        return false
    }
    
    private func setTextField(_ textField: XCUIElement, value: String) {
        tap(textField)

        // Return if the value is already set
        if textField.value as? String == value {
            return
        }

        // Clear any existing text
        if let currentValue = textField.value as? String, !currentValue.isEmpty {
            tap(textField) // second tap should bring up menu
            let selectAll = app.menuItems["Select All"]
            if selectAll.waitForExistence(timeout: UITestTimeouts.short) {
                selectAll.tap()
                textField.typeText(XCUIKeyboardKey.delete.rawValue)
            }
        }

        textField.typeText(value)
    }
    
    // MARK: - Other
    
    private func hasHost(host: String) -> Bool {
        let row = hostRow(host: host)
        return row.waitForExistence(timeout: UITestTimeouts.short)
    }
}
