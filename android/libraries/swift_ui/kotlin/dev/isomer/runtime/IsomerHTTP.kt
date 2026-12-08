package dev.isomer.runtime

// Foundation's HTTP on Android: what `URLSession`'s data, upload and
// download tasks send through (IsomerNetworkHost's `HTTPHost`, Swift's
// shared/isomer_network_host/NetworkHost.swift). One exchange over the
// platform's HttpURLConnection, on threads of its own, made the way
// URLSession makes it on Apple's platforms: redirects followed (http to
// https and back included, which HttpURLConnection will not do itself),
// an error status answered like any other, the body whole and its content
// coding undone, and a failure to get any answer reported as the
// `NetworkTransportError.Reason` it is.
//
// Swift-free (no generated `SwiftUIBridge`), so both of Android's
// deliveries use it: the compiled one through NetworkHosts.kt, the wasm one
// (WasmView) through WasmNetworkHosts.kt.

import android.Manifest
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.system.ErrnoException
import android.system.OsConstants
import java.io.EOFException
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.MalformedURLException
import java.net.NoRouteToHostException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.GZIPInputStream
import java.util.zip.InflaterInputStream
import javax.net.ssl.SSLException
import org.json.JSONArray
import org.json.JSONException

/**
 * A failure to get any answer, as IsomerNetworkHost reads it: the message
 * starts with the reason (`NetworkTransportError.Reason`'s raw value) and a
 * colon, then says what happened ("timedOut: Read timed out").
 */
class NetworkHostException(val reason: String, detail: String) : IOException("$reason: $detail") {
    companion object {
        /** `error` as the reason it is, kept as it is when it already is one. */
        fun from(error: Throwable): NetworkHostException =
            error as? NetworkHostException
                ?: NetworkHostException(reasonFor(error), error.message ?: error.javaClass.simpleName)

        /**
         * The reason for what Android's stack threw. Its exceptions are
         * checked most specific first: a SocketTimeoutException is also an
         * InterruptedIOException, an SSLHandshakeException an IOException.
         */
        fun reasonFor(error: Throwable): String {
            if (error is NetworkHostException) return error.reason
            // Unreachable networks show as errno beneath the exception.
            val errno = generateSequence(error) { it.cause }.filterIsInstance<ErrnoException>().firstOrNull()?.errno
            if (errno == OsConstants.ENETUNREACH || errno == OsConstants.ENETDOWN) return "notConnectedToInternet"
            return when (error) {
                is SocketTimeoutException -> "timedOut"
                // Without a network a host's name doesn't resolve either:
                // tell the two apart where the app may ask (ACCESS_NETWORK_STATE).
                is UnknownHostException -> if (offline()) "notConnectedToInternet" else "cannotFindHost"
                is ConnectException, is NoRouteToHostException ->
                    if (offline()) "notConnectedToInternet" else "cannotConnectToHost"
                is SSLException -> "secureConnectionFailed"
                // HttpURLConnection's word for an answer cut short, or for
                // one that isn't HTTP; otherwise for a request it won't make.
                is java.net.ProtocolException -> when {
                    error.message?.contains("end of stream") == true -> "networkConnectionLost"
                    error.message?.contains("status line") == true -> "badServerResponse"
                    else -> "unknown"
                }
                is InterruptedIOException, is InterruptedException,
                is java.util.concurrent.CancellationException -> "cancelled"
                // The connection broke after it was made: reset, a pipe
                // broken, the stream ended early.
                is SocketException, is EOFException -> "networkConnectionLost"
                else -> "unknown"
            }
        }

        /** Whether the device has no network at all; false when it can't tell. */
        private fun offline(): Boolean {
            val context = HostServices.appContext ?: return false
            if (context.checkSelfPermission(Manifest.permission.ACCESS_NETWORK_STATE) !=
                PackageManager.PERMISSION_GRANTED) return false
            val manager = context.getSystemService(ConnectivityManager::class.java) ?: return false
            return try { manager.activeNetwork == null } catch (_: SecurityException) { false }
        }
    }
}

/** Header fields as the JSON IsomerNetworkHost passes: `[["name", "value"], …]`. */
object NetworkHeaders {
    fun parse(json: String): List<Pair<String, String>> = try {
        val array = JSONArray(json)
        (0 until array.length()).mapNotNull { index ->
            val pair = array.optJSONArray(index)
            if (pair != null && pair.length() == 2) pair.getString(0) to pair.getString(1) else null
        }
    } catch (_: JSONException) {
        emptyList()
    }

    fun json(fields: List<Pair<String, String>>): String =
        JSONArray().apply { for ((name, value) in fields) put(JSONArray().put(name).put(value)) }.toString()

    /** A JSON array of strings (the subprotocols a WebSocket offers). */
    fun strings(json: String): List<String> = try {
        val array = JSONArray(json)
        (0 until array.length()).map { array.getString(it) }
    } catch (_: JSONException) {
        emptyList()
    }
}

object IsomerHTTP {
    /** What an exchange received: `url` is where it ended, "" when no
     *  redirect led away from the request's own. */
    class Response(val status: Int, val headers: List<Pair<String, String>>, val body: ByteArray, val url: String)

    /** How many redirects one exchange follows (OkHttp's and Chrome's 20). */
    const val MAX_REDIRECTS = 20

    private val serial = AtomicInteger(1)

    // Exchanges block their thread (HttpURLConnection is blocking): a thread
    // each, kept a minute for the next.
    private val exchanges = Executors.newCachedThreadPool { work ->
        Thread(work, "isomer-http-${serial.getAndIncrement()}").apply { isDaemon = true }
    }

    /** Makes the exchange on a thread of its own and answers `done` there. */
    fun send(
        method: String, url: String, headers: List<Pair<String, String>>, body: ByteArray, timeout: Double,
        done: (Result<Response>) -> Unit,
    ) {
        exchanges.execute {
            val result = try {
                Result.success(exchange(method, url, headers, body, timeout))
            } catch (error: Throwable) {
                Result.failure(NetworkHostException.from(error))
            }
            done(result)
        }
    }

    /** The same exchange with its body written to `file` as it arrives
     *  (URLSession's download tasks): the response's body empty. */
    fun download(
        method: String, url: String, headers: List<Pair<String, String>>, body: ByteArray, timeout: Double,
        file: File, done: (Result<Response>) -> Unit,
    ) {
        exchanges.execute {
            val result = try {
                Result.success(exchange(method, url, headers, body, timeout, file))
            } catch (error: Throwable) {
                file.delete()
                Result.failure(NetworkHostException.from(error))
            }
            done(result)
        }
    }

    /**
     * One exchange, blocking. `timeout` (seconds) bounds the connection and
     * each wait for more of the answer, as `URLRequest.timeoutInterval`
     * does; 0 or less waits as long as the server takes.
     */
    fun exchange(
        method: String, url: String, headers: List<Pair<String, String>>, body: ByteArray, timeout: Double,
        file: File? = null,
    ): Response {
        val connected = connect(method, url, headers, body, timeout)
        val connection = connected.connection
        if (file != null) {
            write(connection, connected.status, connected.fields, file)
            return Response(connected.status, connected.fields, ByteArray(0), connected.url)
        }
        val raw = read(connection, connected.status)
        return Response(connected.status, connected.fields, decoded(raw, connected.fields), connected.url)
    }

    /** An exchange's answer whose body is still to be read from `connection`. */
    private class Connected(
        val connection: HttpURLConnection, val status: Int, val fields: List<Pair<String, String>>, val url: String,
    )

    /** The request sent and its redirects followed, to the answer's head. */
    private fun connect(
        method: String, url: String, headers: List<Pair<String, String>>, body: ByteArray, timeout: Double,
    ): Connected {
        var current = try { URL(url) } catch (_: MalformedURLException) {
            throw NetworkHostException("unknown", "not a URL: $url")
        }
        var verb = method.ifEmpty { "GET" }
        var fields = headers
        var payload = body
        val millis = if (timeout.isFinite() && timeout > 0) (timeout * 1000).toLong().coerceIn(1, Int.MAX_VALUE.toLong()).toInt() else 0
        var redirects = 0
        while (true) {
            val connection = current.openConnection() as HttpURLConnection
            connection.connectTimeout = millis
            connection.readTimeout = millis
            // Followed below: HttpURLConnection never follows a redirect to
            // another scheme, and URLSession does.
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.requestMethod = verb
            val named = HashSet<String>()
            for ((name, value) in fields) {
                // The length is the body's, set below.
                if (name.equals("Content-Length", ignoreCase = true)) continue
                if (named.add(name.lowercase())) connection.setRequestProperty(name, value)
                else connection.addRequestProperty(name, value)
            }
            // A GET or HEAD sends no body (HttpURLConnection would turn the
            // request into a POST to send one).
            val sends = payload.isNotEmpty() && verb != "GET" && verb != "HEAD"
            if (sends) {
                connection.doOutput = true
                connection.setFixedLengthStreamingMode(payload.size)
                connection.outputStream.use { it.write(payload) }
            }
            val status = connection.responseCode
            if (status == -1) throw NetworkHostException("badServerResponse", "the answer from $current is not HTTP")
            val location = connection.getHeaderField("Location")
            val next = if (status in REDIRECTS && location != null) {
                try { URL(current, location) } catch (_: MalformedURLException) { null }
            } else {
                null
            }
            if (next != null && (next.protocol == "http" || next.protocol == "https")) {
                if (++redirects > MAX_REDIRECTS) {
                    connection.disconnect()
                    throw NetworkHostException("unknown", "more than $MAX_REDIRECTS redirects from $url")
                }
                // Read to the end, so the connection can carry the next request.
                try { read(connection, status) } catch (_: IOException) { connection.disconnect() }
                // A 303, and a 301 or 302 answering a POST, become a GET with
                // no body, as browsers and URLSession make them; 307 and 308
                // repeat the request as it was.
                if ((status == 303 && verb != "HEAD") || ((status == 301 || status == 302) && verb == "POST")) {
                    verb = "GET"
                    payload = ByteArray(0)
                    fields = fields.filterNot { (name, _) -> name.lowercase() in BODY_FIELDS }
                }
                // Credentials stay with the host they were meant for.
                if (!next.host.equals(current.host, ignoreCase = true)) {
                    fields = fields.filterNot { (name, _) -> name.equals("Authorization", ignoreCase = true) }
                }
                current = next
                continue
            }
            return Connected(connection, status, fields(connection), if (redirects > 0) current.toString() else "")
        }
    }

    // MARK: Bodies read as they arrive (IsomerNetworkHost's `HTTPStreamHost`)

    /** An open exchange's head: `id` for `read` and `stop`. */
    class StreamHead(val id: Int, val status: Int, val headers: List<Pair<String, String>>, val url: String)

    private class Stream(val connected: Connected) {
        /** The body, its content coding undone: made at the first read (a
         *  GZIPInputStream reads the coding's header when it is made). */
        var body: InputStream? = null
        @Volatile var stopped = false
        /** A read is under way (a second waits for it: one at a time). */
        @Volatile var reading = false
        /** When it was last opened or read, for `reap`. */
        @Volatile var touched = System.nanoTime()
        /** Closed by `reap`, not by the guest: its next read fails. */
        @Volatile var reaped = false
    }

    /**
     * How long a stream may go unread before `reap` closes it: a guest that
     * neither reads a body to its end nor stops it (its page gone, its task
     * dropped) would otherwise keep its connection for good. Five minutes,
     * or the seconds in the system property `debug.isomer.stream_idle_s`
     * (`adb shell setprop`; the network probe's check sets it short).
     */
    private val idleNanos: Long = run {
        val seconds = try {
            val properties = Class.forName("android.os.SystemProperties")
            (properties.getMethod("get", String::class.java).invoke(null, "debug.isomer.stream_idle_s") as? String)
                ?.toLongOrNull()
        } catch (_: Throwable) {
            null
        }
        (seconds?.takeIf { it > 0 } ?: 5L * 60) * 1_000_000_000L
    }

    private val streams = java.util.concurrent.ConcurrentHashMap<Int, Stream>()
    private val streamIDs = AtomicInteger(0)
    /** Streams `reap` closed that no read has been told of yet, and when
     *  (`System.nanoTime`): kept for one more idle limit (a guest that hasn't
     *  read by then is gone), so that the set doesn't grow for good. */
    private val reapedIDs = java.util.concurrent.ConcurrentHashMap<Int, Long>()

    /** Sweeps for unread streams (`reap`), on a timer, while any stream is
     *  open or any reaped one is remembered: started by `open`, stopped by
     *  the sweep that finds neither (both under `sweepLock`, so that a
     *  stream opened as the last sweep stops always has one). */
    private val sweeper = java.util.concurrent.Executors.newSingleThreadScheduledExecutor { work ->
        Thread(work, "isomer-http-reaper").apply { isDaemon = true }
    }
    private val sweepLock = Any()
    private var sweep: java.util.concurrent.ScheduledFuture<*>? = null

    private fun startSweeping() = synchronized(sweepLock) {
        if (sweep == null) {
            val every = maxOf(idleNanos / 2, 50_000_000L)
            sweep = sweeper.scheduleWithFixedDelay({ reap() }, every, every, java.util.concurrent.TimeUnit.NANOSECONDS)
        }
    }

    /** Sends the request and answers `done` with the response's head, on a
     *  thread of its own; the body waits for `read`. */
    fun open(
        method: String, url: String, headers: List<Pair<String, String>>, body: ByteArray, timeout: Double,
        done: (Result<StreamHead>) -> Unit,
    ) {
        exchanges.execute {
            val result = try {
                val connected = connect(method, url, headers, body, timeout)
                val id = streamIDs.incrementAndGet()
                streams[id] = Stream(connected)
                startSweeping()
                Result.success(StreamHead(id, connected.status, connected.fields, connected.url))
            } catch (error: Throwable) {
                Result.failure(NetworkHostException.from(error))
            }
            done(result)
        }
    }

    /**
     * The next part of exchange `id`'s body, as much as has arrived (at
     * least a byte, at most 64 KB): answers `done` with it on a thread of its
     * own, or with an empty part once the body ended or the exchange was
     * stopped. A failure ends the exchange; so does going unread past
     * `idleNanos` (`reap`), after which a read fails.
     */
    fun read(id: Int, done: (Result<ByteArray>) -> Unit) {
        val stream = streams[id]
            ?: return done(if (reapedIDs.remove(id) != null) Result.failure(reapedFailure()) else Result.success(ByteArray(0)))
        stream.touched = System.nanoTime()
        exchanges.execute {
            // One read of a stream at a time: two would interleave its parts.
            val result = synchronized(stream) {
                stream.reading = true
                try { readPart(id, stream) } finally {
                    stream.reading = false
                    stream.touched = System.nanoTime()
                }
            }
            done(result)
        }
    }

    /** One read of `stream`'s body, on an exchange thread. */
    private fun readPart(id: Int, stream: Stream): Result<ByteArray> {
        if (stream.stopped) return stopped(stream)
        return try {
            val input = stream.body ?: opened(stream.connected).also { stream.body = it }
            // Stopped while its body was opened (end() found none to close):
            // closed here, so nothing keeps the connection.
            if (stream.stopped) {
                close(stream)
                return stopped(stream)
            }
            val buffer = ByteArray(1 shl 16)
            val count = input.read(buffer)
            if (count < 0) {
                end(id)
                Result.success(ByteArray(0))
            } else {
                Result.success(buffer.copyOf(count))
            }
        } catch (error: Throwable) {
            end(id)
            if (stream.stopped) stopped(stream) else Result.failure(NetworkHostException.from(error))
        }
    }

    /** What a read of a stopped stream answers: nothing more, or, reaped, a failure. */
    private fun stopped(stream: Stream): Result<ByteArray> =
        if (stream.reaped) Result.failure(reapedFailure()) else Result.success(ByteArray(0))

    /** What a read of a reaped stream fails with. Reported as a timeout, as
     *  the request's own idle timeout is (URLError.timedOut, the code Apple's
     *  URLSession gives its idle timeouts): both mean the exchange went quiet
     *  too long, the request's at the network, this one in the app, and the
     *  message says which. */
    private fun reapedFailure() =
        NetworkHostException("timedOut", "the body went unread for ${idleNanos / 1_000_000_000} s and its stream was closed")

    /** Closes every stream no read has touched for `idleNanos` (none is
     *  under way): the guest that opened it has let it go. Its next read
     *  fails. Forgets reaped streams no read asked after for another idle
     *  limit, and stops sweeping once no stream is open and none is
     *  remembered (`open` starts it again). */
    private fun reap() {
        val now = System.nanoTime()
        for ((id, stream) in streams) {
            if (!stream.reading && now - stream.touched > idleNanos) {
                stream.reaped = true
                stream.stopped = true
                reapedIDs[id] = now
                end(id)
            }
        }
        // (An iterator, not removeIf: that is API 24, the minimum 23.)
        val remembered = reapedIDs.entries.iterator()
        while (remembered.hasNext()) {
            if (now - remembered.next().value > idleNanos) remembered.remove()
        }
        synchronized(sweepLock) {
            if (streams.isEmpty() && reapedIDs.isEmpty()) {
                sweep?.cancel(false)
                sweep = null
            }
        }
    }

    /** Stops exchange `id`: its connection closed, a read waiting on it answered empty. */
    fun stop(id: Int) {
        val stream = streams[id] ?: return
        stream.stopped = true
        end(id)
    }

    private fun end(id: Int) {
        val stream = streams.remove(id) ?: return
        close(stream)
    }

    private fun close(stream: Stream) {
        try { stream.body?.close() } catch (_: IOException) {}
        stream.connected.connection.disconnect()
    }

    /** The body of an answer, its content coding undone as `decoded` undoes it. */
    private fun opened(connected: Connected): InputStream {
        val connection = connected.connection
        val stream: InputStream = (if (connected.status >= 400) connection.errorStream else connection.inputStream)
            ?: ByteArray(0).inputStream()
        val coding = connected.fields.lastOrNull { it.first.equals("Content-Encoding", ignoreCase = true) }
            ?.second?.trim()?.lowercase()
        return when (coding) {
            "gzip", "x-gzip" -> GZIPInputStream(stream)
            "deflate" -> InflaterInputStream(stream)
            else -> stream
        }
    }

    private val REDIRECTS = setOf(301, 302, 303, 307, 308)

    /** What describes a body, dropped with it when a redirect turns the request into a GET. */
    private val BODY_FIELDS = setOf("content-type", "content-encoding", "content-language", "content-location")

    /** The answer's header fields in the order they came, each repeat its own pair. */
    private fun fields(connection: HttpURLConnection): List<Pair<String, String>> {
        val fields = ArrayList<Pair<String, String>>()
        var index = 0
        while (true) {
            val value = connection.getHeaderField(index) ?: break
            val name = connection.getHeaderFieldKey(index)
            index++
            // Index 0 is the status line (no name); Android's stack adds
            // fields of its own (X-Android-Sent-Millis…) the server never sent.
            if (name == null || name.startsWith("X-Android-", ignoreCase = true)) continue
            fields.add(name to value)
        }
        return fields
    }

    /** The whole body: an error status's through `errorStream`. */
    private fun read(connection: HttpURLConnection, status: Int): ByteArray {
        val stream: InputStream? = if (status >= 400) connection.errorStream else connection.inputStream
        return stream?.use { it.readBytes() } ?: ByteArray(0)
    }

    /** The body streamed to `file` as it arrives, its content coding undone
     *  as `decoded` undoes it, never held whole. */
    private fun write(connection: HttpURLConnection, status: Int, fields: List<Pair<String, String>>, file: File) {
        val stream: InputStream = (if (status >= 400) connection.errorStream else connection.inputStream)
            ?: ByteArray(0).inputStream()
        val coding = fields.lastOrNull { it.first.equals("Content-Encoding", ignoreCase = true) }
            ?.second?.trim()?.lowercase()
        val body = when (coding) {
            "gzip", "x-gzip" -> GZIPInputStream(stream)
            "deflate" -> InflaterInputStream(stream)
            else -> stream
        }
        file.parentFile?.mkdirs()
        body.use { input -> FileOutputStream(file).use { output -> input.copyTo(output, 1 shl 16) } }
    }

    /**
     * The body with its content coding undone. HttpURLConnection undoes
     * gzip itself (and drops the field) when it asked for it; a request
     * that named its own Accept-Encoding gets the coded body, undone here.
     */
    private fun decoded(body: ByteArray, fields: List<Pair<String, String>>): ByteArray {
        if (body.isEmpty()) return body
        val coding = fields.lastOrNull { it.first.equals("Content-Encoding", ignoreCase = true) }
            ?.second?.trim()?.lowercase() ?: return body
        val stream = when (coding) {
            "gzip", "x-gzip" -> GZIPInputStream(body.inputStream())
            "deflate" -> InflaterInputStream(body.inputStream())
            else -> return body
        }
        return try {
            stream.use { it.readBytes() }
        } catch (error: IOException) {
            throw NetworkHostException("unknown", "cannot decode the $coding body: ${error.message}")
        }
    }
}
