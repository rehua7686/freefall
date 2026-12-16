import Foundation
import FreefallClient
import FreefallCore
import Testing
@testable import FreefallApp

/// Custom endpoints (a gateway or proxy) per provider: stored in the app,
/// handed only to the brain the app starts, and named in the disclosure.

@MainActor
@Test func savingAnEndpointAppliesItAndTheCompanysOwnAPIIsNotCustom() {
    let state = onboardingState()
    state.provider = "Anthropic"

    state.setEndpoint("https://gateway.example.net/v1", for: "Anthropic")
    #expect(state.endpoints["Anthropic"] == "https://gateway.example.net/v1")
    #expect(state.customBaseURL(for: "Anthropic") == "https://gateway.example.net/v1")
    #expect(state.childBaseURLs == ["anthropic": "https://gateway.example.net/v1"])

    // The company's own API, typed in, is not a custom endpoint: the
    // disclosure names the company alone, but the brain still gets the URL
    // so it overrides an endpoint inherited from the app's environment.
    state.setEndpoint("https://api.anthropic.com/v1", for: "Anthropic")
    #expect(state.customBaseURL(for: "Anthropic") == nil)
    #expect(state.childBaseURLs == ["anthropic": "https://api.anthropic.com/v1"])
    #expect(state.recipients(includeLive: false) == ["Anthropic"])  // the gateway is gone from the disclosure

    // Clearing applies too.
    state.setEndpoint("", for: "Anthropic")
    #expect(state.endpoints["Anthropic"] == nil)
}

@MainActor
@Test func anEndpointForAProviderThatIsNotSelectedStaysDormant() {
    let state = onboardingState()
    state.provider = "OpenAI"
    state.setEndpoint("https://gw.example.com/v1", for: "Anthropic")
    // Shown when Anthropic is being configured...
    #expect(state.customBaseURL(for: "Anthropic") == "https://gw.example.com/v1")
    // ...but the brain the app starts gets only the selected provider's
    // endpoint: the OpenAI key it still gets for voice keeps going to OpenAI.
    #expect(state.childBaseURLs == [:])
    state.provider = "Anthropic"
    #expect(state.childBaseURLs == ["anthropic": "https://gw.example.com/v1"])
    // The disclosure names the gateway's host.
    #expect(state.recipients(includeLive: false) == ["Anthropic via gw.example.com"])
}

@MainActor
@Test func endpointsSurviveARelaunch() {
    KeychainStore.service = "ai.freefall.onboarding-tests"  // never the real keys
    let suite = "ai.freefall.app.endpoint-tests"
    guard let store = UserDefaults(suiteName: suite) else { return }
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    AppState(store: store).setEndpoint("https://gw.example.com/v1", for: "OpenRouter")
    #expect(AppState(store: store).endpoints["OpenRouter"] == "https://gw.example.com/v1")
}

/// Only providers with a key check offer the Endpoint row; Local is Ollama on
/// this Mac, and the ChatGPT plan uses the Codex CLI's own sign-in.
@Test func onlyKeyProvidersHaveAnEndpointRoute() {
    for provider in BrainLaunch.providers {
        let hasKey = provider.keyAccount != nil
        #expect((KeyCheck.route(provider.name) != nil) == hasKey)
    }
}

@MainActor
@Test func anExternalBrainKeepsTheCompanyInTheDisclosure() {
    let state = onboardingState()
    state.provider = "Anthropic"
    state.setEndpoint("https://gateway.example.net/v1", for: "Anthropic")
    // Auto-start off: the app never reaches an external brain with the
    // override, so the disclosure names the company, not the gateway.
    state.autoStartBrain = false
    #expect(!state.managedBrain)
    #expect(state.effectiveCustomBaseURL == nil)
    #expect(state.recipients(includeLive: false) == ["Anthropic"])
    // Auto-start on with a local brain: the saved endpoint is named again.
    state.autoStartBrain = true
    #expect(state.recipients(includeLive: false) == ["Anthropic via gateway.example.net"])
    // A remote brain URL is never managed, even with auto-start on.
    state.brainURL = "wss://brain.example.com/v1/session"
    #expect(!state.managedBrain)
    #expect(state.recipients(includeLive: false) == ["Anthropic"])
}
