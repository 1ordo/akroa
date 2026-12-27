// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import java.io.File
import java.util.UUID

/**
 * Requests the server still has to hear about: "forget this stretch of time"
 * and "delete this recording". They are written to disk the moment they are
 * decided, so they survive being offline, a restart, or a kill.
 */
@Serializable
data class ServerOp(
    val id: String = UUID.randomUUID().toString(),
    val type: Type,
    val from: String? = null,
    val to: String? = null,
    @SerialName("client_id") val clientId: String? = null,
    val error: ErrorInfo? = null,
) {
    @Serializable
    enum class Type {
        @SerialName("forget") FORGET,
        @SerialName("delete") DELETE,
    }
}

class ServerOps(dir: File) {
    private val file = File(dir, FILE_NAME)
    private val lock = Any()

    fun all(): List<ServerOp> = synchronized(lock) { read() }
    fun pending(): List<ServerOp> = all().filter { it.error == null }
    fun failed(): List<ServerOp> = all().filter { it.error != null }

    fun add(op: ServerOp) = synchronized(lock) { write(read() + op) }
    fun remove(id: String) = synchronized(lock) { write(read().filterNot { it.id == id }) }
    fun markFailed(id: String, error: ErrorInfo) = synchronized(lock) {
        write(read().map { if (it.id == id) it.copy(error = error) else it })
    }

    /** Puts refused requests back in line, for when the person fixes the server address or token. */
    fun retryFailed() = synchronized(lock) { write(read().map { it.copy(error = null) }) }

    private fun read(): List<ServerOp> = try {
        if (file.exists()) CoreJson.decodeFromString(SERIALIZER, file.readText()) else emptyList()
    } catch (_: Exception) {
        emptyList()
    }

    private fun write(ops: List<ServerOp>) =
        RecordingStore.atomicWrite(file, CoreJson.encodeToString(SERIALIZER, ops))

    companion object {
        const val FILE_NAME = "server_ops.json"
        private val SERIALIZER = ListSerializer(ServerOp.serializer())
    }
}
