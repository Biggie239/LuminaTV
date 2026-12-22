import Testing
@testable import IPTVPresence

@Test func serverKeyEqualToLocalIsKept() {
    #expect(PresenceKeyPolicy.decide(localKeyID: "aa", server: .present(keyID: "aa")) == .keepLocal)
}

@Test func differingServerKeyWins() {
    #expect(PresenceKeyPolicy.decide(localKeyID: "aa", server: .present(keyID: "bb")) == .adoptServer)
}

@Test func missingLocalKeyAdoptsServerKey() {
    #expect(PresenceKeyPolicy.decide(localKeyID: nil, server: .present(keyID: "bb")) == .adoptServer)
}

@Test func newKeyOnlyWhenServerHasNone() {
    #expect(PresenceKeyPolicy.decide(localKeyID: nil, server: .absent) == .createNew)
    #expect(PresenceKeyPolicy.decide(localKeyID: "aa", server: .absent) == .createNew)
}

@Test func unavailableServerNeverCreatesOrAdopts() {
    #expect(PresenceKeyPolicy.decide(localKeyID: "aa", server: .unavailable) == .keepLocal)
    #expect(PresenceKeyPolicy.decide(localKeyID: nil, server: .unavailable) == .unavailable)
}

@Test func keyIDMismatchForcesRefetch() {
    #expect(PresenceKeyPolicy.mustRefetch(sealedKeyID: "bb", localKeyID: "aa"))
    #expect(PresenceKeyPolicy.mustRefetch(sealedKeyID: "bb", localKeyID: nil))
    #expect(PresenceKeyPolicy.mustRefetch(sealedKeyID: "aa", localKeyID: "aa") == false)
}

@Test func saveConflictAlwaysTakesServer() {
    #expect(PresenceKeyPolicy.resolveSaveConflict(localKeyID: "aa", serverKeyID: "bb") == .adoptServer)
    #expect(PresenceKeyPolicy.resolveSaveConflict(localKeyID: nil, serverKeyID: "bb") == .adoptServer)
    #expect(PresenceKeyPolicy.resolveSaveConflict(localKeyID: "bb", serverKeyID: "bb") == .keepLocal)
}
