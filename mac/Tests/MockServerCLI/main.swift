// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation
import MockServer

// Runs the mock server by hand, to point the app at it.
//   swift run mock-server [port] [token]
// It keeps everything in memory and forgets it when stopped.
let arguments = CommandLine.arguments
let port = arguments.count > 1 ? UInt16(arguments[1]) ?? 8787 : 8787
let token = arguments.count > 2 ? arguments[2] : "test-token"

let server = MockServer(token: token)
do {
    try server.start(port: port)
} catch {
    FileHandle.standardError.write(Data("mock server: \(error.localizedDescription)\n".utf8))
    exit(1)
}
print("Mock server on \(server.baseURL)")
print("Token: \(token)")
print("Press Control-C to stop.")

var seen = 0
Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
    let log = server.log
    for line in log.dropFirst(seen) { print(line) }
    seen = log.count
}
RunLoop.main.run()
