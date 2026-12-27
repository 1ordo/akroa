// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import app.akroa.core.ServerAddress.Check
import app.akroa.core.ServerAddress.Problem
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class ServerAddressTest {
    @Test fun httpsIsAccepted() {
        assertEquals(Check.Ok("https://example.org"), ServerAddress.check(" https://example.org/ ", allowCleartext = false))
    }

    @Test fun plainHttpIsRefusedExceptInTheLocalTestBuild() {
        assertEquals(Check.Bad(Problem.NEEDS_HTTPS), ServerAddress.check("http://example.org", allowCleartext = false))
        assertEquals(Check.Ok("http://10.0.2.2:8787"), ServerAddress.check("http://10.0.2.2:8787", allowCleartext = true))
    }

    @Test fun nonsenseIsRefused() {
        assertEquals(Check.Bad(Problem.EMPTY), ServerAddress.check("  ", allowCleartext = false))
        assertEquals(Check.Bad(Problem.NOT_AN_ADDRESS), ServerAddress.check("example", allowCleartext = false))
        assertEquals(Check.Bad(Problem.NOT_AN_ADDRESS), ServerAddress.check("ftp://example.org", allowCleartext = true))
    }

    @Test fun bothQrShapesAreRead() {
        assertEquals(Pairing.Payload("https://example.org", "abc"), Pairing.parse("""{"url":"https://example.org","token":"abc"}"""))
        assertEquals(
            Pairing.Payload("https://example.org:8443", "a b"),
            Pairing.parse("akroa://pair?url=https%3A%2F%2Fexample.org%3A8443&token=a+b"),
        )
        assertNull(Pairing.parse("https://example.org"))
        assertNull(Pairing.parse("""{"url":"https://example.org"}"""))
    }
}
