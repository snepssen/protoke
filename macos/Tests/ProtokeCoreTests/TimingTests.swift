import Testing
@testable import ProtokeCore

@Test func timingCannotCrossMatchedWords() {
    var draft = TimingDraft(low: 0.5, high: 2, start: 0.7, end: 1.5)
    draft.moveStart(to: -2)
    draft.moveEnd(to: 10)
    #expect(draft.start == 0.5)
    #expect(draft.end == 2)
    draft.moveStart(to: 2)
    #expect(draft.start == 2 - TimingDraft.minimum)
}

@Test func timingKeepsMinimumOrRequiresUntimed() {
    var draft = TimingDraft(low: 1, high: 2, start: 1.3, end: 1.6)
    draft.moveEnd(to: 0)
    #expect(draft.end == 1.3 + TimingDraft.minimum)
    let tooShort = TimingDraft(low: 1, high: 1.04, start: 1, end: 1.04)
    #expect(!tooShort.canSave)
}

@Test func draggingTheWordKeepsItsDuration() {
    var draft = TimingDraft(low: 24, high: 52, start: 25, end: 50)
    draft.moveEnd(to: 25.8)
    draft.moveWord(to: 23)
    #expect(draft.start == 24)
    #expect(abs(draft.end - 24.8) < 0.0001)
    draft.moveWord(to: 52)
    #expect(draft.end == 52)
    #expect(abs(draft.start - 51.2) < 0.0001)
}

@Test func acceptsSecondsAndTimelineTimestamps() {
    #expect(parseStudioTime("25.75") == 25.75)
    #expect(parseStudioTime("1:57.440") == 117.44)
    #expect(parseStudioTime("1:60") == nil)
    #expect(parseStudioTime("nan") == nil)
}
