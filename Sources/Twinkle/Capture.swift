import AppKit
import AVFoundation
import CoreAudio
import TwinkleCore

/// The camera and microphone. Which sites may use them is in settings.json
/// (`allowCamera`, `allowMicrophone`), decided in Tab; here is macOS's side:
/// its own permission for Twinkle as a whole, and which device is used.
extension CaptureKind {
    /// For menu items and sentences: "Allow Camera for This Site", "the camera".
    var title: String { self == .camera ? "Camera" : "Microphone" }
    var name: String { title.lowercased() }

    private var mediaType: AVMediaType { self == .camera ? .video : .audio }

    static func describe(_ kinds: [CaptureKind]) -> String {
        kinds.map { "the \($0.name)" }.joined(separator: " and ")
    }

    /// macOS asks once whether Twinkle may use it; `done` hears the answer,
    /// or the one given before.
    @MainActor func requestSystemAccess(_ done: @escaping @MainActor (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: mediaType) { allowed in
            DispatchQueue.main.async { done(allowed) }
        }
    }
}

/// Tools › Camera and Tools › Microphone: the devices connected, with a
/// check on the one sites get unless they ask for another themselves.
@MainActor
final class CaptureDeviceMenu: NSObject, NSMenuDelegate {
    static let camera = CaptureDeviceMenu(.camera)
    static let microphone = CaptureDeviceMenu(.microphone)

    let menu: NSMenu
    private let kind: CaptureKind

    private init(_ kind: CaptureKind) {
        self.kind = kind
        menu = NSMenu(title: kind.title)
        super.init()
        menu.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        switch kind {
        case .camera:
            // The first is nil until macOS lets Twinkle use cameras.
            let current = (AVCaptureDevice.systemPreferredCamera ?? AVCaptureDevice.userPreferredCamera)?.uniqueID
            for camera in Self.cameras() {
                add(camera.localizedName, camera.uniqueID, on: camera.uniqueID == current)
            }
        case .microphone:
            // WebKit has no setting of its own for this: it uses the Mac's.
            let note = NSMenuItem(title: "Sound Input for the Whole Mac", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            let current = AudioInputs.current
            for input in AudioInputs.all() {
                add(input.name, input.id, on: input.id == current)
            }
        }
        if !menu.items.contains(where: { $0.action != nil }) {
            menu.removeAllItems()
            menu.addItem(withTitle: "No \(kind.title)s", action: nil, keyEquivalent: "")
        }
    }

    private func add(_ title: String, _ device: Any, on: Bool) {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = device
        item.state = on ? .on : .off
        menu.addItem(item)
    }

    @objc private func choose(_ item: NSMenuItem) {
        switch kind {
        case .camera:
            guard let id = item.representedObject as? String, let camera = AVCaptureDevice(uniqueID: id) else { return }
            // Twinkle's own preference, which macOS remembers for it. WebKit
            // gives pages the system's preferred camera, which follows it.
            AVCaptureDevice.userPreferredCamera = camera
        case .microphone:
            guard let id = item.representedObject as? AudioObjectID else { return }
            guard AudioInputs.choose(id) else {
                Status.show("Couldn't change the Mac's sound input.")
                return
            }
        }
        Status.show(item.title, detail: "\(kind.title): \(item.title). Pages already using another one may need a reload.")
    }

    private static func cameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
                                         mediaType: .video, position: .unspecified).devices
    }
}

/// The Mac's sound inputs, as in System Settings › Sound.
enum AudioInputs {
    static func all() -> [(id: AudioObjectID, name: String)] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).compactMap { id in
            canBeInput(id) ? name(id).map { (id, $0) } : nil
        }
    }

    static var current: AudioObjectID? {
        number(kAudioHardwarePropertyDefaultInputDevice, of: AudioObjectID(kAudioObjectSystemObject))
    }

    static func choose(_ id: AudioObjectID) -> Bool {
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &id) == noErr
    }

    private static func canBeInput(_ id: AudioObjectID) -> Bool {
        number(kAudioDevicePropertyDeviceCanBeDefaultDevice, of: id, scope: kAudioObjectPropertyScopeInput) == 1
    }

    private static func name(_ id: AudioObjectID) -> String? {
        var address = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    private static func number(_ selector: AudioObjectPropertySelector, of id: AudioObjectID,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = address(selector, scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}
