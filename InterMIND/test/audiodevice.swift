// Test tool for the installed driver. Talks to Core Audio the way a call app does.
//
//   audiodevice list
//   audiodevice defaults
//   audiodevice wait <uid> present|absent <seconds>
//   audiodevice check <uid> <name> <manufacturer> <inputChannels> <outputChannels>
//   audiodevice loopback <uid> <volume 0...1> [quieter]
//
// Build: swiftc -O -swift-version 5 InterMIND/test/audiodevice.swift -o audiodevice

import CoreAudio
import Foundation

func address(
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
    _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

func allDevices() -> [AudioDeviceID] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var addr = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

func text(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var addr = address(selector)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = withUnsafeMutablePointer(to: &value) {
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0)
    }
    guard status == noErr, let value else { return "" }
    return value.takeRetainedValue() as String
}

func number<T: Numeric>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
    var addr = address(selector, scope)
    guard AudioObjectHasProperty(id, &addr) else { return nil }
    var value: T = 0
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutableBytes(of: &value) {
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0.baseAddress!)
    }
    return status == noErr ? value : nil
}

func channels(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
    var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
    let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return list.reduce(0) { $0 + Int($1.mNumberChannels) }
}

func device(uid: String) -> AudioDeviceID? {
    allDevices().first { text($0, kAudioDevicePropertyDeviceUID) == uid }
}

/// UID of the device the system uses by default for this role, "none" when there is none.
func defaultDevice(_ selector: AudioObjectPropertySelector) -> String {
    let id: AudioDeviceID? = number(AudioObjectID(kAudioObjectSystemObject), selector)
    guard let id, id != kAudioObjectUnknown else { return "none" }
    let uid = text(id, kAudioDevicePropertyDeviceUID)
    return uid.isEmpty ? "none" : uid
}

func describe(_ id: AudioDeviceID) -> String {
    let hidden: UInt32 = number(id, kAudioDevicePropertyIsHidden) ?? 0
    return [
        "name=\(text(id, kAudioObjectPropertyName))",
        "uid=\(text(id, kAudioDevicePropertyDeviceUID))",
        "manufacturer=\(text(id, kAudioObjectPropertyManufacturer))",
        "in=\(channels(id, kAudioObjectPropertyScopeInput))",
        "out=\(channels(id, kAudioObjectPropertyScopeOutput))",
        "hidden=\(hidden)",
    ].joined(separator: " | ")
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
    exit(1)
}

/// Sets the device's volume slider on one scope; returns what the device reports back.
func setVolume(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope, _ volume: Float32) -> Float32? {
    var addr = address(kAudioDevicePropertyVolumeScalar, scope)
    guard AudioObjectHasProperty(id, &addr) else { return nil }
    var value = volume
    let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    guard status == noErr else { fail("could not set the volume (status \(status))") }
    usleep(200_000)
    return number(id, kAudioDevicePropertyVolumeScalar, scope)
}

/// Plays a tone into the device and records what comes back from it, as a call app would
/// hear our microphone. Returns the gain between the two in decibels.
final class Loopback {
    let amplitude = 0.5
    let frequency = 440.0
    let sampleRate: Double
    var phase = 0.0
    var seen = 0
    var measured = 0
    var sumOfSquares = 0.0

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    func cycle(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let step = 2.0 * Double.pi * frequency / sampleRate
        for buffer in UnsafeMutableAudioBufferListPointer(output) {
            let count = Int(buffer.mNumberChannels)
            guard count > 0, let data = buffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * count)
            for frame in 0..<frames {
                let sample = Float32(amplitude * sin(phase))
                phase += step
                for channel in 0..<count { data[frame * count + channel] = sample }
            }
        }
        for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
            let count = Int(buffer.mNumberChannels)
            guard count > 0, let data = buffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * count)
            for frame in 0..<frames {
                seen += 1
                // The first half second is start-up: the ring buffer fills and the tone settles.
                if Double(seen) < sampleRate * 0.5 || Double(measured) >= sampleRate { continue }
                let sample = Double(data[frame * count])
                sumOfSquares += sample * sample
                measured += 1
            }
        }
    }
}

func loopback(_ id: AudioDeviceID) -> Double {
    let rate: Float64 = number(id, kAudioDevicePropertyNominalSampleRate) ?? 48_000
    let loop = Loopback(sampleRate: rate)
    var proc: AudioDeviceIOProcID?
    let created = AudioDeviceCreateIOProcIDWithBlock(&proc, id, nil) { _, input, _, output, _ in
        loop.cycle(input: input, output: output)
    }
    guard created == noErr, let proc else { fail("could not open the device (status \(created))") }
    let started = AudioDeviceStart(id, proc)
    guard started == noErr else { fail("could not start the device (status \(started))") }
    let deadline = Date().addingTimeInterval(6)
    while Double(loop.measured) < rate, Date() < deadline { usleep(50_000) }
    AudioDeviceStop(id, proc)
    AudioDeviceDestroyIOProcID(id, proc)
    guard Double(loop.measured) >= rate else {
        fail("recorded \(loop.measured) frames of \(Int(rate)) in 6 s: the device does not run")
    }
    let recorded = (loop.sumOfSquares / Double(loop.measured)).squareRoot()
    let played = loop.amplitude / 2.0.squareRoot()
    guard recorded > 0 else {
        fail("recorded silence: no microphone permission for this process, or the device is muted")
    }
    return 20 * log10(recorded / played)
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "list":
    for id in allDevices() { print(describe(id)) }

case "defaults":
    // The microphone, the speakers and the device for alert sounds chosen in System Settings.
    print([
        "input=\(defaultDevice(kAudioHardwarePropertyDefaultInputDevice))",
        "output=\(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice))",
        "alerts=\(defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice))",
    ].joined(separator: " | "))

case "wait":
    guard arguments.count == 4, let seconds = Double(arguments[3]) else { fail("usage: wait <uid> present|absent <seconds>") }
    let wanted = arguments[2] == "present"
    let started = Date()
    while true {
        let found = device(uid: arguments[1])
        if (found != nil) == wanted {
            let elapsed = String(format: "%.1f", Date().timeIntervalSince(started))
            print("\(arguments[1]) is \(arguments[2]) after \(elapsed) s" + (found.map { ": " + describe($0) } ?? ""))
            exit(0)
        }
        if Date().timeIntervalSince(started) > seconds {
            for id in allDevices() { print(describe(id)) }
            fail("\(arguments[1]) is not \(arguments[2]) after \(Int(seconds)) s")
        }
        usleep(200_000)
    }

case "check":
    guard arguments.count == 6, let inputs = Int(arguments[4]), let outputs = Int(arguments[5]) else {
        fail("usage: check <uid> <name> <manufacturer> <inputChannels> <outputChannels>")
    }
    guard let id = device(uid: arguments[1]) else { fail("no device with uid \(arguments[1])") }
    print(describe(id))
    let name = text(id, kAudioObjectPropertyName)
    let manufacturer = text(id, kAudioObjectPropertyManufacturer)
    if name != arguments[2] { fail("name is '\(name)', expected '\(arguments[2])'") }
    if manufacturer != arguments[3] { fail("manufacturer is '\(manufacturer)', expected '\(arguments[3])'") }
    if channels(id, kAudioObjectPropertyScopeInput) != inputs { fail("expected \(inputs) input channels") }
    if channels(id, kAudioObjectPropertyScopeOutput) != outputs { fail("expected \(outputs) output channels") }
    let hidden: UInt32 = number(id, kAudioDevicePropertyIsHidden) ?? 0
    if hidden != 0 { fail("the device is hidden from apps") }
    print("OK")

case "loopback":
    guard arguments.count == 3 || arguments.count == 4, let volume = Float32(arguments[2]) else {
        fail("usage: loopback <uid> <volume 0...1> [quieter]")
    }
    guard let id = device(uid: arguments[1]) else { fail("no device with uid \(arguments[1])") }
    let input = setVolume(id, kAudioObjectPropertyScopeInput, volume)
    let output = setVolume(id, kAudioObjectPropertyScopeOutput, volume)
    print("volume slider: input=\(input.map { String($0) } ?? "none") output=\(output.map { String($0) } ?? "none")")
    let gain = loopback(id)
    print(String(format: "gain through the device: %+.2f dB", gain))
    if arguments.count == 4 {
        // Control run against a driver whose slider does change the level: proves that this
        // test can tell the difference.
        if gain > -6 { fail("expected the slider to lower the level") }
    } else if abs(gain) > 0.2 {
        // Unity gain: what the app plays is what the call app records, whatever the slider says.
        fail("expected 0 dB, the slider changes the level")
    }
    print("OK")

default:
    fail("usage: audiodevice list | defaults | wait | check | loopback")
}
