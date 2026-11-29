#!/usr/bin/env swift
import Foundation

// The dependency half of `make lint` (scripts/lint.sh): every target in
// Package.swift lists, among its own dependencies, each module of this package
// and each package product it imports. SwiftPM's native build system reruns a
// target's compile only when one of its own sources or one of its listed
// dependencies' modules changes, so a module imported only through another
// target is invisible to it: change that module and leave the target in
// between's interface as it was, and the importing target keeps its old
// objects and links against symbols that are gone, or links and runs with
// the old layout of a type. A clean build never shows it; an incremental one,
// on a Mac or from CI's build cache, does (docs/ci.md "A build cache").
// SwiftPM's own --explicit-target-dependency-import-check accepts any module
// in the transitive closure, so it cannot catch this. A target's dependency
// counts whatever its condition, since an import under `#if` names the trait
// that the condition does; system modules are left alone.
//
// Usage: scripts/check-imports.swift
// Exit: 0 every import is declared, 1 some are not, 2 the package could not be
// read.

let root = URL(fileURLWithPath: CommandLine.arguments[0])
  .deletingLastPathComponent()  // scripts
  .deletingLastPathComponent()  // the repository
  .standardizedFileURL

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("imports: \(message)\n".utf8))
  exit(2)
}

/// The package as `swift package dump-package` describes it.
func dumpPackage() -> [String: Any] {
  let swift = Process()
  swift.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  swift.arguments = ["swift", "package", "--package-path", root.path, "dump-package"]
  let output = Pipe()
  swift.standardOutput = output
  do { try swift.run() } catch { fail("could not run swift package dump-package: \(error)") }
  let data = output.fileHandleForReading.readDataToEndOfFile()
  swift.waitUntilExit()
  guard swift.terminationStatus == 0,
    let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { fail("swift package dump-package did not describe the package") }
  return package
}

/// The name of each target or product a target depends on: the first element
/// of its `byName`, `target` or `product` entry.
func dependencyNames(of target: [String: Any]) -> Set<String> {
  let dependencies = target["dependencies"] as? [[String: Any]] ?? []
  return Set(
    dependencies.flatMap { dependency in
      dependency.values.compactMap { ($0 as? [Any])?.first as? String }
    }
  )
}

/// The modules a Swift file imports, `@testable` and attributed imports
/// included.
func imports(in text: String) -> Set<String> {
  let expression = try! NSRegularExpression(
    pattern:
      #"^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(\w+)"#,
    options: [.anchorsMatchLines]
  )
  let range = NSRange(text.startIndex..., in: text)
  return Set(
    expression.matches(in: text, range: range).compactMap { match in
      Range(match.range(at: 1), in: text).map { String(text[$0]) }
    }
  )
}

let package = dumpPackage()
let targets = package["targets"] as? [[String: Any]] ?? []
guard !targets.isEmpty else { fail("the package has no targets") }

// The modules a target could import and so must declare: every target here,
// and every product some target depends on, a product's module being named
// for it in each package this one uses.
let targetNames = Set(targets.compactMap { $0["name"] as? String })
let productNames = Set(
  targets.flatMap { target in
    (target["dependencies"] as? [[String: Any]] ?? []).compactMap { dependency in
      (dependency["product"] as? [Any])?.first as? String
    }
  }
)
let declarable = targetNames.union(productNames)

var problems: [String] = []
let named = targets.compactMap { target in (target["name"] as? String).map { ($0, target) } }
for (name, target) in named.sorted(by: { $0.0 < $1.0 }) {
  let folder = (target["type"] as? String) == "test" ? "Tests" : "Sources"
  let path = target["path"] as? String ?? "\(folder)/\(name)"
  let directory = root.appendingPathComponent(path)
  let declared = dependencyNames(of: target)
  guard
    let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
  else { fail("could not read \(path)") }
  var undeclared: [String: String] = [:]
  for case let file as URL in files where file.pathExtension == "swift" {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else {
      fail("could not read \(file.path)")
    }
    for module in imports(in: text)
    where module != name && declarable.contains(module) && !declared.contains(module) {
      let relative = String(file.standardizedFileURL.path.dropFirst(root.path.count + 1))
      undeclared[module] = undeclared[module].map { min($0, relative) } ?? relative
    }
  }
  for (module, file) in undeclared.sorted(by: { $0.key < $1.key }) {
    problems.append("\(file): \(name) imports \(module) but does not depend on it in Package.swift")
  }
}

if problems.isEmpty {
  print("imports: passed, \(targets.count) targets")
} else {
  for problem in problems { FileHandle.standardError.write(Data("\(problem)\n".utf8)) }
  FileHandle.standardError.write(
    Data(
      "imports: failed, \(problems.count) imports not among their target's dependencies; add each to it\n"
        .utf8
    )
  )
  exit(1)
}
