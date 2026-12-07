import Darwin
import Foundation

// Compare payload retention in fresh processes. Synthetic data only; this is not an app benchmark.
@main
struct MemoryBenchmark {
  static func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    precondition(status == KERN_SUCCESS)
    return info.phys_footprint
  }

  static func main() throws {
    let mode = CommandLine.arguments.dropFirst().first ?? "disk"
    let root = FileManager.default.temporaryDirectory.appending(path: "maccy-benchmark-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PayloadStore(directory: root)
    var retained: [Data] = []
    var keys: [String] = []
    let baseline = footprint()
    for index in 0..<64 {
      try autoreleasepool {
        let data = Data(repeating: UInt8(index), count: 4 * 1024 * 1024)
        if mode == "inline" { retained.append(data) } else { keys.append(try store.write(data)) }
      }
    }
    try withExtendedLifetime((retained, keys)) {
      let result: [String: Any] = [
        "mode": mode, "items": 64, "payloadMiB": 256,
        "baselineBytes": baseline, "footprintBytes": footprint(),
        "retainedPayloadBytes": retained.reduce(0) { $0 + $1.count },
        "diskReferences": keys.count
      ]
      let bytes = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
      print(String(decoding: bytes, as: UTF8.self))
    }
  }
}
