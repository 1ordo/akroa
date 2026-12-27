// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class QrTest {
    /** A camera frame as CameraX hands it over: brightness only, rows padded to [stride]. */
    private fun frame(text: String, size: Int = 320, stride: Int = 352, dark: Int = 20, light: Int = 235): ByteArray {
        val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size)
        val out = ByteArray(stride * size) { 0x7F }
        for (y in 0 until size) for (x in 0 until size) out[y * stride + x] = (if (matrix[x, y]) dark else light).toByte()
        return out
    }

    @Test fun aSetupCodeIsReadFromAFrameAndUnderstood() {
        val text = "akroa://pair?url=https%3A%2F%2Fnotes.example.org&token=abc-123"

        val read = QrReader().decode(frame(text), 352, 320, 320)

        assertEquals(text, read)
        assertEquals(Pairing.Payload("https://notes.example.org", "abc-123"), Pairing.parse(read!!))
    }

    @Test fun aLightCodeOnADarkPageIsReadToo() {
        val text = """{"url":"https://notes.example.org","token":"abc-123"}"""

        val read = QrReader().decode(frame(text, dark = 235, light = 20), 352, 320, 320)

        assertEquals(text, read)
    }

    @Test fun aFrameWithoutACodeGivesNothing() {
        assertNull(QrReader().decode(ByteArray(352 * 320) { (it % 7 * 30).toByte() }, 352, 320, 320))
    }

    @Test fun aFrameThatIsTooShortGivesNothing() {
        assertNull(QrReader().decode(ByteArray(10), 352, 320, 320))
    }
}
