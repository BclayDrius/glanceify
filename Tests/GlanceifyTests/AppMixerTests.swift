import CoreAudio
import Testing
@testable import Glanceify

struct AppMixerTests {
    @Test func helpersBelongToTheirApp() {
        let chrome = "/Applications/Google Chrome.app"
        let helper = chrome + "/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        #expect(AppMixer.appKey(ownPath: helper, responsiblePath: chrome + "/Contents/MacOS/Google Chrome") == chrome)
        #expect(AppMixer.appKey(ownPath: helper, responsiblePath: nil) == chrome)
        // Safari plays through a system XPC service; it counts as Safari.
        let webkit = "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"
        #expect(AppMixer.appKey(ownPath: webkit, responsiblePath: "/Applications/Safari.app/Contents/MacOS/Safari") == "/Applications/Safari.app")
        // A window opened by another app still belongs to its own app.
        let studio = "/Applications/RobloxStudio.app"
        #expect(AppMixer.appKey(ownPath: studio + "/Contents/MacOS/RobloxStudio", responsiblePath: "/Applications/claude.app/Contents/MacOS/claude") == studio)
        #expect(AppMixer.appKey(ownPath: "/usr/sbin/coreaudiod", responsiblePath: nil) == nil)
        #expect(AppMixer.appKey(ownPath: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter", responsiblePath: nil) == nil)
    }

    /// Renders one buffer of a constant stereo signal (left 0.8, right 0.4).
    private func render(gain: Float, outputChannels: Int) -> [Float] {
        let frames = 4
        var input: [Float] = Array([[Float]](repeating: [0.8, 0.4], count: frames).joined())
        var output = [Float](repeating: 9, count: frames * outputChannels)
        let level = MixerLevel(gain)
        input.withUnsafeMutableBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(inBytes.count), mData: inBytes.baseAddress))
                var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(outputChannels), mDataByteSize: UInt32(outBytes.count), mData: outBytes.baseAddress))
                level.render(input: &inList, output: &outList)
            }
        }
        return Array(output.prefix(outputChannels))
    }

    @Test func gainScalesBothSidesAndSilencesExtraChannels() {
        #expect(render(gain: 0.5, outputChannels: 2) == [0.4, 0.2])
        #expect(render(gain: 0, outputChannels: 2) == [0, 0])
        #expect(render(gain: 1, outputChannels: 4) == [0.8, 0.4, 0, 0])
        #expect(abs(render(gain: 1, outputChannels: 1)[0] - 0.6) < 0.0001)
    }

    @MainActor @Test func hundredPercentIsUntouched() {
        #expect(AppMixer.Setting().isNeutral)
        #expect(!AppMixer.Setting(volume: 0.5).isNeutral)
        #expect(!AppMixer.Setting(volume: 1, muted: true).isNeutral)
        #expect(AppMixer.Setting(volume: 0.5).gain == 0.25)
    }
}
