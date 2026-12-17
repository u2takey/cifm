import Carbon
import Foundation

/// Global macOS keyboard shortcuts using Carbon RegisterEventHotKey (no Accessibility permission needed).
/// Default shortcuts (⌃⌥ + key):
/// - ⌃⌥Space: Play / Pause
/// - ⌃⌥Right: Next Track
/// - ⌃⌥Left:  Previous Track
/// - ⌃⌥L:     Like / Unlike
/// - ⌃⌥A:     Mark AI & Skip
/// - ⌃⌥I:     Toggle Island
@MainActor
public final class GlobalHotKeyManager {
    public enum Action: UInt32, CaseIterable {
        case playPause = 1
        case nextTrack = 2
        case previousTrack = 3
        case toggleLike = 4
        case markAI = 5
        case toggleIsland = 6

        public var label: String {
            switch self {
            case .playPause: return "播放 / 暂停"
            case .nextTrack: return "下一首"
            case .previousTrack: return "上一首"
            case .toggleLike: return "喜欢 / 取消喜欢"
            case .markAI: return "标为 AI 并跳过"
            case .toggleIsland: return "展开 / 收起灵动岛"
            }
        }

        public var shortcutDisplay: String {
            switch self {
            case .playPause: return "⌃ ⌥ Space"
            case .nextTrack: return "⌃ ⌥ →"
            case .previousTrack: return "⌃ ⌥ ←"
            case .toggleLike: return "⌃ ⌥ L"
            case .markAI: return "⌃ ⌥ A"
            case .toggleIsland: return "⌃ ⌥ I"
            }
        }

        var keyCode: UInt32 {
            switch self {
            case .playPause: return UInt32(kVK_Space)
            case .nextTrack: return UInt32(kVK_RightArrow)
            case .previousTrack: return UInt32(kVK_LeftArrow)
            case .toggleLike: return UInt32(kVK_ANSI_L)
            case .markAI: return UInt32(kVK_ANSI_A)
            case .toggleIsland: return UInt32(kVK_ANSI_I)
            }
        }
    }

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var onAction: ((Action) -> Void)?
    private static weak var sharedInstance: GlobalHotKeyManager?

    public init() {}

    public func register(enabled: Bool, handler: @escaping (Action) -> Void) {
        unregister()
        self.onAction = handler
        guard enabled else { return }

        Self.sharedInstance = self

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if status == noErr, let action = Action(rawValue: hotKeyID.id) {
                    Task { @MainActor in
                        GlobalHotKeyManager.sharedInstance?.onAction?(action)
                    }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        let modifiers = UInt32(controlKey | optionKey)
        let signature: OSType = 0x4349464D // 'CIFM'

        for action in Action.allCases {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: signature, id: action.rawValue)
            let err = RegisterEventHotKey(
                action.keyCode,
                modifiers,
                id,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if err == noErr, let ref {
                hotKeyRefs.append(ref)
            }
        }
    }

    public func unregister() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
