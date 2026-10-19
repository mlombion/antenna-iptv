package com.malick.antenna.tv.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

/**
 * A playlist link (M3U), the other kind of source next to Xtream subscriptions: iptv-org's free channels, a provider's
 * "m3u_plus" link. Each entry is a channel with its own address. Same reading rules as the Apple apps.
 */
class M3uPlaylist(val url: String) {
    class PlaylistException(message: String) : Exception(message)

    suspend fun load(): Lineup = withContext(Dispatchers.IO) {
        val req = Request.Builder().url(url).header("User-Agent", "Mozilla/5.0 Antenna-IPTV").build()
        val text = try {
            http.newCall(req).execute().use { r ->
                if (!r.isSuccessful) throw PlaylistException("Couldn't download the playlist. The server answered ${r.code}.")
                r.body?.string().orEmpty()
            }
        } catch (e: PlaylistException) {
            throw e
        } catch (e: Exception) {
            throw PlaylistException("Couldn't download the playlist. ${e.message ?: ""}".trim())
        }
        parse(text)
    }

    companion object {
        private val http = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS).build()
        private val attr = Regex("""([A-Za-z0-9-]+)="([^"]*)"""")
        private val resolution = Regex("""\s*\((\d{3,4})[pi]\)""")

        /** "iptv-org.github.io/iptv/index.m3u" → "https://…"; null when it can't be a link. */
        fun normalize(text: String): String? {
            var t = text.trim()
            if (t.isEmpty()) return null
            if (!t.contains("://")) t = "https://$t"
            val scheme = t.substringBefore("://").lowercase()
            return if (scheme == "http" || scheme == "https") t else null
        }

        fun parse(text: String): Lineup {
            if (!text.contains("#EXTINF") && !text.contains("#EXTM3U")) throw PlaylistException("That link isn't an M3U playlist.")
            val channels = ArrayList<Channel>()
            val groups = LinkedHashMap<String, String>()
            val used = HashSet<Int>()
            var name: String? = null
            var attrs: Map<String, String> = emptyMap()
            var group: String? = null
            var userAgent: String? = null
            var referrer: String? = null

            for (raw in text.lineSequence()) {
                val line = raw.trim()
                when {
                    line.isEmpty() -> {}
                    line.startsWith("#EXTINF") -> {
                        // Attributes come before the first comma that's outside quotes; the name after it.
                        var inQuotes = false
                        var split = -1
                        for (i in line.indices) {
                            val c = line[i]
                            if (c == '"') inQuotes = !inQuotes else if (c == ',' && !inQuotes) { split = i; break }
                        }
                        val head = if (split >= 0) line.substring(0, split) else line
                        name = if (split >= 0) line.substring(split + 1).trim() else ""
                        attrs = attr.findAll(head).associate { it.groupValues[1].lowercase() to it.groupValues[2] }
                        group = null; userAgent = null; referrer = null
                    }
                    line.startsWith("#EXTGRP:") -> group = line.substring(8).trim()
                    line.startsWith("#EXTVLCOPT:http-user-agent=") -> userAgent = line.substringAfter("=")
                    line.startsWith("#EXTVLCOPT:http-referrer=") -> referrer = line.substringAfter("=")
                    line.startsWith("#") -> {}
                    name != null && line.contains("://") -> {
                        // "Animation;Kids" → "Animation"; none goes to "Other".
                        val groupName = (attrs["group-title"] ?: group ?: "").split(';').first().trim()
                        val categoryId = if (groupName.isEmpty() || groupName.equals("undefined", true)) "" else groupName
                        if (categoryId.isNotEmpty()) groups[categoryId] = groupName
                        val title = name!!.ifEmpty { attrs["tvg-name"] ?: "Channel" }
                        var (clean, quality) = Channel.clean(title)
                        // "(576p)": the picture size, shown as a quality badge instead of in the name.
                        resolution.find(clean)?.let { m ->
                            val lines = m.groupValues[1].toIntOrNull() ?: 0
                            if (quality == null) quality = when { lines >= 2160 -> "4K"; lines >= 1080 -> "FHD"; lines >= 720 -> "HD"; else -> "SD" }
                            clean = clean.removeRange(m.range).trim()
                        }
                        // Stable across reloads, so favorites survive the playlist changing order (same rule as the Apple apps).
                        var id = (fnv("$line|$title") and 0x7FFFFFFF).toInt()
                        while (!used.add(id)) id = (id + 1) and 0x7FFFFFFF
                        channels += Channel(id, channels.size + 1, title, clean, quality,
                            attrs["tvg-logo"]?.takeIf { it.startsWith("http") }, categoryId, attrs["tvg-id"]?.ifEmpty { null },
                            line, attrs["http-user-agent"] ?: userAgent, attrs["http-referrer"] ?: referrer)
                        name = null
                    }
                }
            }
            if (channels.isEmpty()) throw PlaylistException(if (text.contains("#EXTINF")) "The playlist has no channels." else "That link isn't an M3U playlist.")
            val categories = groups.map { LiveCategory(it.key, it.value) }.sortedBy { it.name.lowercase() }
            return Lineup(AccountInfo("Active", null, null, emptyList()), categories, channels, System.currentTimeMillis())
        }

        /** FNV-1a over UTF-8, as `String.stableHash` on Apple. */
        private fun fnv(s: String): Long {
            var h = 2166136261L
            for (b in s.toByteArray(Charsets.UTF_8)) { h = h xor (b.toLong() and 0xFF); h = (h * 16777619L) and 0xFFFFFFFFL }
            return h
        }
    }
}
