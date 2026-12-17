import Testing
@testable import DPIManager

struct FontSmoothingTests {
    @Test func valuesAndLabelsRoundTrip() {
        let expected: [(FontSmoothing, Int?, String)] = [
            (.system, nil, "System"), (.off, 0, "Off"), (.light, 1, "Light"),
            (.medium, 2, "Medium"), (.strong, 3, "Strong"),
        ]
        #expect(FontSmoothing.allCases.count == expected.count)
        for (smoothing, value, label) in expected {
            #expect(smoothing.value == value)
            #expect(smoothing.label == label)
            #expect(FontSmoothing(value: value) == smoothing)
        }
    }

    @Test func unknownValuesMeanSystem() {
        #expect(FontSmoothing(value: 7) == .system)
    }

    @Test func systemDeletesTheKeyAndTheOthersWriteIt() {
        #expect(FontSmoothing.defaultsArguments(for: .system) == ["-currentHost", "delete", "-g", "AppleFontSmoothing"])
        #expect(FontSmoothing.defaultsArguments(for: .medium)
                == ["-currentHost", "write", "-g", "AppleFontSmoothing", "-int", "2"])
        #expect(FontSmoothing.defaultsArguments(for: .off).suffix(2) == ["-int", "0"])
    }
}
