// TEMPORARY PROBE for issue #128, never merged: renders the debug panel's
// snapshots in many windows through `--snapshot`'s own window-server path and
// logs, for every window, where the OCR boxes were laid out and the pixels
// drawn at each box's left and right edge.
import AppKit
import Foundation
import SnapshotDiff
import SwiftUI

extension EnvironmentValues {
  @Entry var ocrProbeTag: String? = nil
}

enum OCRBoxProbe {
  struct Drawn {
    var geometry: CGRect = .zero
    var fitted: CGSize = .zero
    var boxes: [CGRect] = []
    var canvas: CGRect?
    var passes = 0
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var drawn: [String: Drawn] = [:]

  static func record(_ tag: String?, geometry: CGRect, fitted: CGSize, boxes: [CGRect]) {
    guard let tag else { return }
    lock.withLock {
      var entry = drawn[tag] ?? Drawn()
      entry.geometry = geometry
      entry.fitted = fitted
      entry.boxes = boxes
      entry.passes += 1
      drawn[tag] = entry
    }
  }

  static func recordCanvas(_ tag: String?, _ frame: CGRect) {
    guard let tag else { return }
    lock.withLock {
      var entry = drawn[tag] ?? Drawn()
      entry.canvas = frame
      drawn[tag] = entry
    }
  }

  static func take(_ tag: String) -> Drawn? {
    lock.withLock { drawn.removeValue(forKey: tag) }
  }

  static var windows: Int? {
    ProcessInfo.processInfo.environment["ATHINA_OCR_PROBE_WINDOWS"].flatMap(Int.init)
  }

  struct Job {
    let spec: Snapshots.Spec
    let appearance: NSAppearance.Name
    let index: Int
  }

  @MainActor
  final class Results {
    var jobs: ArraySlice<Job>
    var lines: [String] = []
    var seen: Set<String> = []
    var counts: [String: [String: Int]] = [:]
    var unsettled: [String: Int] = [:]
    init(_ jobs: [Job]) { self.jobs = jobs[...] }
  }

  @MainActor
  static func run(windows: Int, into directory: URL) async throws {
    let names: Set = ["debug-panel", "debug-panel-calls", "debug-panel-replay", "debug-panel-calls-replay"]
    let specs = Snapshots.specs().filter { names.contains($0.name) }
    var jobs: [Job] = []
    for index in 0..<windows {
      for appearance in Snapshots.appearances {
        for spec in specs { jobs.append(Job(spec: spec, appearance: appearance, index: index)) }
      }
    }
    try FileManager.default.createDirectory(
      at: directory.appending(path: "crops"),
      withIntermediateDirectories: true
    )
    print("probe: \(jobs.count) windows, ScreenCaptureKit \(CGPreflightScreenCaptureAccess())")
    let results = Results(jobs)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<4 {
        group.addTask { try await lane(results, into: directory) }
      }
      try await group.waitForAll()
    }
    try (results.lines.joined(separator: "\n") + "\n")
      .write(to: directory.appending(path: "probe.ndjson"), atomically: true, encoding: .utf8)
    for name in results.counts.keys.sorted() {
      let counts = results.counts[name] ?? [:]
      let text = counts.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }
        .joined(separator: " ")
      print("probe: \(name) unsettled=\(results.unsettled[name] ?? 0) \(text)")
    }
  }

  @MainActor
  private static func lane(_ results: Results, into directory: URL) async throws {
    while let job = results.jobs.popFirst() {
      try await probe(job, into: directory, results: results)
    }
  }

  @MainActor
  private static func probe(_ job: Job, into directory: URL, results: Results) async throws {
    let name = job.spec.fileName(in: job.appearance)
    let tag = "\(name)#\(job.index)"
    let view = job.spec.view.environment(job.spec.state).environment(\.ocrProbeTag, tag)
    let bitmap = try await Snapshots.renderInWindow(
      view,
      size: job.spec.size,
      appearance: job.appearance,
      capture: Snapshots.fromWindowServer,
      agreeingWith: nil
    )
    let drawn = take(tag)
    guard let bitmap, let drawn else {
      results.unsettled[name, default: 0] += 1
      results.lines.append(#"{"name":"\#(name)","index":\#(job.index),"settled":false}"#)
      return
    }
    let scale = CGFloat(bitmap.width) / job.spec.size.width
    let canvas =
      drawn.canvas
      ?? CGRect(
        x: drawn.geometry.minX + (drawn.geometry.width - drawn.fitted.width) / 2,
        y: drawn.geometry.minY + (drawn.geometry.height - drawn.fitted.height) / 2,
        width: drawn.fitted.width,
        height: drawn.fitted.height
      )
    let x0 = max(0, Int((canvas.minX * scale).rounded(.down)) - 2)
    let x1 = min(bitmap.width, Int((canvas.maxX * scale).rounded(.up)) + 2)
    let y0 = max(0, Int((canvas.minY * scale).rounded(.down)) - 2)
    let y1 = min(bitmap.height, Int((canvas.maxY * scale).rounded(.up)) + 2)
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    var crop: [UInt8] = []
    crop.reserveCapacity((x1 - x0) * (y1 - y0) * 4)
    for y in y0..<y1 {
      for x in x0..<x1 {
        let pixel = bitmap[x, y]
        for byte in [pixel.0, pixel.1, pixel.2, pixel.3] {
          hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
          crop.append(byte)
        }
      }
    }
    let hashText = String(hash, radix: 16)
    results.counts[name, default: [:]][hashText, default: 0] += 1
    if results.seen.insert("\(name)-\(hashText)").inserted {
      try Bitmap(width: x1 - x0, height: y1 - y0, pixels: crop)
        .writePNG(to: directory.appending(path: "crops/\(name)-\(hashText).png"))
    }
    var edges: [String] = []
    for box in drawn.boxes {
      let placed = box.offsetBy(dx: canvas.minX, dy: canvas.minY)
      let row = Int((placed.midY * scale).rounded(.down))
      for edge in [placed.minX, placed.maxX] {
        let column = Int((edge * scale).rounded(.down))
        let values = (column - 2...column + 2).map { x -> String in
          guard x >= 0, x < bitmap.width, row >= 0, row < bitmap.height else { return "-" }
          return String(bitmap[x, row].0)
        }
        edges.append(values.joined(separator: " "))
      }
    }
    func numbers(_ rect: CGRect) -> [Double] {
      [rect.minX, rect.minY, rect.width, rect.height].map { Double($0) }
    }
    let line: [String: Any] = [
      "name": name,
      "index": job.index,
      "settled": true,
      "scale": Double(scale),
      "geometry": numbers(drawn.geometry),
      "fitted": [Double(drawn.fitted.width), Double(drawn.fitted.height)],
      "canvas": numbers(canvas),
      "canvasMeasured": drawn.canvas != nil,
      "passes": drawn.passes,
      "boxes": drawn.boxes.map(numbers),
      "crop": [x0, y0, x1 - x0, y1 - y0],
      "hash": hashText,
      "edges": edges,
    ]
    let data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
    results.lines.append(String(decoding: data, as: UTF8.self))
  }
}
