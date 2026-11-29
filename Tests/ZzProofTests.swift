import Testing

@Suite struct ZzProofTests {
    @Test func proofRuns() { #expect(1 + 1 == 2) }
}
