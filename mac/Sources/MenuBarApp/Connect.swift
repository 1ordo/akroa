// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import Foundation

/// Sets the server from the command line, while the app is not running:
///
///     printf '%s' "$TOKEN" | Akroa --connect https://akroa.example.com
///
/// The token is read from standard input, so it is never an argument, never in
/// the shell history and never printed. It goes into the Keychain under this
/// app's own name, exactly as the Settings window would store it.
///
/// Recordings already waiting on this Mac were made while no server was set.
/// They are held first, so connecting does not send them.
enum Connect {
    static var requested: Bool { CommandLine.arguments.contains("--connect") }

    static func run() -> Never {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--connect"), index + 1 < arguments.count else { fail("Usage: --connect <address>, with the token on standard input.") }
        let address = arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        let token = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let config = ServerConfig(address: address, token: token) else {
            fail("The address has to start with https:// or http://, and the token can't be empty.")
        }

        var settings = AppSettings.load()
        let tokens = KeychainTokenStore()
        let store = RecordingStore(paths: .standard())
        let hadServer = ServerConfig(address: settings.serverURL, token: tokens.token() ?? "") != nil
        let held = hadServer ? 0 : Hold.holdWaiting(in: store)

        // Ask the server first: a wrong address or token changes nothing.
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var problem: String?
        Task {
            do { _ = try await ServerAPI(config: config).health() } catch { problem = error.localizedDescription }
            done.signal()
        }
        done.wait()
        if let problem { fail("The server did not accept this: \(problem)") }

        do { try tokens.setToken(token) } catch { fail("The token could not be saved in the Keychain: \(error.localizedDescription)") }
        settings.serverURL = address
        settings.save()
        UserDefaults.standard.synchronize()
        print("Connected to \(config.baseURL.host ?? address). \(Hold.count(in: store)) recording(s) kept on this Mac\(held > 0 ? ", \(held) of them held just now" : "").")
        exit(0)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
