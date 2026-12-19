import Foundation
import Libbox

/// 与 Dart 端 `ClientStatus` 对齐的实时状态载荷。
struct ClientStatusPayload: Encodable {
    let memory: Int64
    let goroutines: Int32
    let connectionsIn: Int32
    let connectionsOut: Int32
    let trafficAvailable: Bool
    let uplink: Int64
    let downlink: Int64
    let uplinkTotal: Int64
    let downlinkTotal: Int64

    init(message: LibboxStatusMessage) {
        self.memory = message.memory
        self.goroutines = message.goroutines
        self.connectionsIn = message.connectionsIn
        self.connectionsOut = message.connectionsOut
        self.trafficAvailable = message.trafficAvailable
        self.uplink = message.uplink
        self.downlink = message.downlink
        self.uplinkTotal = message.uplinkTotal
        self.downlinkTotal = message.downlinkTotal
    }
}

/// 与 Dart 端 `ClientGroup` 对齐的策略组载荷。
struct ClientGroupPayload: Encodable {
    let tag: String
    let type: String
    let selectable: Bool
    let selected: String
    let isExpand: Bool
    let items: [ClientGroupItemPayload]

    init(group: LibboxOutboundGroup) {
        self.tag = group.tag
        self.type = group.type
        self.selectable = group.selectable
        self.selected = group.selected
        self.isExpand = group.isExpand
        var list: [ClientGroupItemPayload] = []
        if let iterator = group.getItems() {
            while iterator.hasNext() {
                if let item = iterator.next() {
                    list.append(ClientGroupItemPayload(item: item))
                }
            }
        }
        self.items = list
    }
}

/// 与 Dart 端 `GroupItem` 对齐的出站节点载荷。
struct ClientGroupItemPayload: Encodable {
    let tag: String
    let type: String
    let urlTestTime: Int64
    let urlTestDelay: Int32

    init(item: LibboxOutboundGroupItem) {
        self.tag = item.tag
        self.type = item.type
        self.urlTestTime = item.urlTestTime
        self.urlTestDelay = item.urlTestDelay
    }
}

/// 与 Dart 端 `ClientClashMode` 对齐的 Clash 模式载荷。
struct ClientClashModePayload: Encodable {
    let modes: [String]
    var currentMode: String
}

/// 与 Dart 端 `ClientLog` 对齐的内核日志载荷。
struct ClientLogPayload: Encodable {
    let level: Int32
    let message: String

    init(entry: LibboxLogEntry) {
        self.level = entry.level
        self.message = entry.message
    }
}

/// 扩展侧写入 `<AppGroup>/last_tunnel_error.json` 的结构化错误载荷。
struct TunnelErrorRecord: Codable {
    let code: String
    let message: String
    let timestamp: TimeInterval
}

enum ClientPayloadEncoder {
    private static let encoder = JSONEncoder()

    static func encodeToString<T: Encodable>(_ value: T) -> String? {
        guard let data = try? encoder.encode(value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
