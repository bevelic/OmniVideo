import Foundation

struct Cue: Identifiable, Sendable {
  let id: Int
  let start: Double
  let end: Double
  let text: String
  static func parse(_ raw: String) -> [Cue] {
    let normalized = core(1, raw)
    return normalized.components(separatedBy: "\n\n").enumerated().compactMap { index, block in
      let lines = block.split(separator: "\n")
      guard lines.count >= 3 else { return nil }
      let times = String(lines[1]).components(separatedBy: " --> ")
      guard times.count == 2, let a = time(times[0]), let b = time(times[1]), a >= 0, b > a,
        b < 8_640_000
      else { return nil }
      return Cue(id: index, start: a, end: b, text: lines.dropFirst(2).joined(separator: "\n"))
    }
  }
  static func time(_ s: String) -> Double? {
    let parts = s.replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap {
      Double($0)
    }
    guard parts.count == 3 else { return nil }
    return parts.reduce(0) { $0 * 60 + $1 }
  }
  static func trim(_ cues: [Cue], from: Double, to: Double, speed: Double = 1) -> String {
    var blocks = [String]()
    for cue in cues where cue.start < to && cue.end > from {
      let a = max(from, cue.start) - from
      let b = min(to, cue.end) - from
      blocks.append("\(blocks.count+1)\n\(stamp(a/speed)) --> \(stamp(b/speed))\n" + cue.text)
    }
    return blocks.joined(separator: "\n\n")
  }
  static func chapters(_ cues: [Cue]) -> [Cue] {
    var previous = -180.0
    return cues.filter { cue in
      guard cue.start - previous >= 180 else { return false }
      previous = cue.start
      return true
    }
  }
}
