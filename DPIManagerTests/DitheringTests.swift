import Foundation
import IOKit
import Testing
@testable import DPIManager

struct DitheringTests {
    @Test func applySetsOnlyDiffering() {
        let framebuffers = [
            Framebuffer(registryID: 1, isExternal: false, ditherEnabled: true),
            Framebuffer(registryID: 2, isExternal: true, ditherEnabled: false),
            Framebuffer(registryID: 3, isExternal: true, ditherEnabled: nil),
        ]
        var calls: [(UInt64, Bool)] = []
        let env = Dithering.Environment(
            framebuffers: { framebuffers },
            setDither: { id, enabled in
                calls.append((id, enabled))
                return KERN_SUCCESS
            }
        )

        let changes = Dithering.apply(enabled: false, environment: env)

        #expect(calls.count == 1)
        #expect(calls.first?.0 == 1)
        #expect(calls.first?.1 == false)
        #expect(changes == [Dithering.Change(framebuffer: framebuffers[0], result: KERN_SUCCESS)])
    }

    @Test func applyReportsFailure() {
        let framebuffers = [
            Framebuffer(registryID: 10, isExternal: false, ditherEnabled: true),
            Framebuffer(registryID: 20, isExternal: true, ditherEnabled: true),
        ]
        var calls: [(UInt64, Bool)] = []
        let env = Dithering.Environment(
            framebuffers: { framebuffers },
            setDither: { id, enabled in
                calls.append((id, enabled))
                return id == 10 ? KERN_FAILURE : KERN_SUCCESS
            }
        )

        let changes = Dithering.apply(enabled: false, environment: env)

        #expect(calls.count == 2)
        #expect(changes == [
            Dithering.Change(framebuffer: framebuffers[0], result: KERN_FAILURE),
            Dithering.Change(framebuffer: framebuffers[1], result: KERN_SUCCESS),
        ])
    }

    @Test func applyNothingWhenAllMatch() {
        let framebuffers = [
            Framebuffer(registryID: 1, isExternal: false, ditherEnabled: false),
            Framebuffer(registryID: 2, isExternal: true, ditherEnabled: nil),
        ]
        var called = false
        let env = Dithering.Environment(
            framebuffers: { framebuffers },
            setDither: { _, _ in
                called = true
                return KERN_SUCCESS
            }
        )

        let changes = Dithering.apply(enabled: false, environment: env)

        #expect(!called)
        #expect(changes.isEmpty)
    }

    @Test func isSupportedReflectsDitherProperty() {
        let unsupported = Dithering.Environment(
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: nil)] },
            setDither: { _, _ in KERN_FAILURE }
        )
        let empty = Dithering.Environment(framebuffers: { [] }, setDither: { _, _ in KERN_FAILURE })
        let supported = Dithering.Environment(
            framebuffers: {
                [
                    Framebuffer(registryID: 1, isExternal: false, ditherEnabled: nil),
                    Framebuffer(registryID: 2, isExternal: true, ditherEnabled: true),
                ]
            },
            setDither: { _, _ in KERN_FAILURE }
        )

        #expect(!Dithering.isSupported(environment: unsupported))
        #expect(!Dithering.isSupported(environment: empty))
        #expect(Dithering.isSupported(environment: supported))
    }

    @Test func summaryStrings() {
        let off1 = Framebuffer(registryID: 1, isExternal: false, ditherEnabled: false)
        let off2 = Framebuffer(registryID: 2, isExternal: true, ditherEnabled: false)
        let on1 = Framebuffer(registryID: 3, isExternal: false, ditherEnabled: true)
        let on2 = Framebuffer(registryID: 4, isExternal: true, ditherEnabled: true)
        let missing = Framebuffer(registryID: 5, isExternal: true, ditherEnabled: nil)

        #expect(Dithering.summary([]) == "Not available on this Mac.")
        #expect(Dithering.summary([missing]) == "Not available on this Mac.")
        #expect(Dithering.summary([off1]) == "Off on 1 display.")
        #expect(Dithering.summary([off1, missing]) == "Off on 1 display.")
        #expect(Dithering.summary([off1, off2]) == "Off on 2 displays.")
        #expect(Dithering.summary([on1]) == "On.")
        #expect(Dithering.summary([on1, on2, missing]) == "On.")
        #expect(Dithering.summary([off1, on1]) == "Off on 1 of 2 displays.")
        #expect(Dithering.summary([off1, off2, on1, missing]) == "Off on 2 of 3 displays.")
    }

    @Test func boolValueDecodesKnownForms() {
        #expect(Dithering.boolValue(kCFBooleanTrue as Any) == true)
        #expect(Dithering.boolValue(kCFBooleanFalse as Any) == false)
        #expect(Dithering.boolValue(NSNumber(value: 1)) == true)
        #expect(Dithering.boolValue(NSNumber(value: 0)) == false)
        #expect(Dithering.boolValue(Data([1, 0, 0, 0])) == true)
        #expect(Dithering.boolValue(Data([0, 0, 0, 0])) == false)
        #expect(Dithering.boolValue(Data()) == nil)
        #expect(Dithering.boolValue("Yes") == nil)
    }
}
