// carcrumb-replay: replays a sensor trace (JSON Lines) through the pure detection reducer and
// prints when departure / parking were detected, the park point distances and the start
// point outcome (docs/FIELD_TEST.md "Kayıt tekrar (replay)").
//
//   swift run carcrumb-replay [--json] <trace.jsonl>
//
// SwiftPM only (Package.swift); not part of the app pod (excluded in the podspec). Foundation
// only, so it also builds on Linux (swift Docker image). All logic lives in
// `TraceReport` (ios/Detection, tested); this file only reads the file and prints.
// Use it on anonymised traces (`node scripts/anonymize-trace.js`); the output never contains
// coordinates, device names or uids, and error messages never contain record content.
import CarCrumbDetection
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

func fail(_ message: String, code: Int32) -> Never {
  FileHandle.standardError.write(Data("carcrumb-replay: \(message)\n".utf8))
  exit(code)
}

let usage = "usage: carcrumb-replay [--json] <trace.jsonl>"
var json = false
var paths: [String] = []
for argument in CommandLine.arguments.dropFirst() {
  switch argument {
  case "--json": json = true
  case "-h", "--help":
    print(usage)
    exit(0)
  default:
    if argument.hasPrefix("-") { fail("unknown option \(argument)\n\(usage)", code: 2) }
    paths.append(argument)
  }
}
guard paths.count == 1 else { fail(usage, code: 2) }

guard let data = FileManager.default.contents(atPath: paths[0]) else {
  fail("cannot read the trace file", code: 1)
}

let report: TraceReport
do {
  report = try TraceReport.analyze(jsonLines: data)
} catch let TraceFormatError.invalidLine(line, reason) {
  fail("line \(line): \(reason)", code: 1)
} catch {
  fail("cannot decode the trace", code: 1)
}

if json {
  do {
    FileHandle.standardOutput.write(try report.jsonData())
  } catch {
    fail("cannot encode the report", code: 1)
  }
} else {
  FileHandle.standardOutput.write(Data(report.text().utf8))
}
