// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.mock

/**
 * Runs the mock server on its own, for trying the app by hand:
 *
 *   ./gradlew :mock-server:run --args="8795 test-token"
 *
 * The first word is the port. Pick another if 8795 is taken on your machine.
 * It listens on this machine only. From the emulator this machine is 10.0.2.2, so the
 * address for the app's local test build is http://10.0.2.2:8795. For a real phone on the
 * same Wi-Fi add the word `lan`, and stop the server when you are done:
 *
 *   ./gradlew :mock-server:run --args="8795 test-token lan"
 */
fun main(args: Array<String>) {
    val port = args.getOrNull(0)?.toIntOrNull() ?: 8795
    val token = args.getOrNull(1) ?: "test-token"
    val lan = args.getOrNull(2) == "lan"
    val server = MockAkroaServer(token, port, lan)
    println("Mock Akroa server on http://127.0.0.1:${server.port}  (token: $token${if (lan) ", open to the local network" else ""})")
    println("Every request is printed below. Ctrl+C stops it.")
    var seen = 0
    while (true) {
        Thread.sleep(300)
        val log = server.log
        while (seen < log.size) println(log[seen++])
    }
}
