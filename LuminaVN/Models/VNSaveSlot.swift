import Foundation

struct VNSaveSlot: Identifiable, Codable, Equatable {
    /// Slot index: 0 = Quick Save, 1...12 = Manual Slots
    let slotIndex: Int
    var savedAt: Date
    var summaryText: String
    var speakerName: String
    var chapterTitle: String
    var engineRawValue: String
    /// Opaque JSON-encoded engine snapshot (script position, call stack, variables, active media)
    var engineSnapshotData: Data
    /// Optional JPEG thumbnail bytes
    var thumbnailData: Data?

    var id: Int { slotIndex }

    var slotTitle: String {
        slotIndex == 0 ? "快速存档 (Q.Save)" : String(format: "存档 %02d", slotIndex)
    }

    var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter.string(from: savedAt)
    }
}
