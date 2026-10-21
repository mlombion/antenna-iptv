package com.malick.antenna.tv.data.stremio

import android.content.Context
import android.hardware.display.DisplayManager
import android.view.Display
import java.util.Locale

/**
 * What a source is, read from what add-ons write in its name and description (Torrentio and the like:
 * "4k HDR", "💾 12.3 GB", "👤 230"): picture size, HDR, file size, seeders. Used to filter and sort the list.
 * Same rules as `SourceInfo` in the Apple apps.
 */
data class SourceInfo(
    /** "4K", "1440p", "1080p", "720p", "SD", or null when the add-on doesn't say. */
    val quality: String?,
    /** "DV", "HDR10+", "HDR", or null for a standard (SDR) picture. */
    val hdr: String?,
    val sizeBytes: Long?,
    val seeders: Int?,
) {
    val qualityRank: Int get() = QUALITIES.indexOf(quality).let { if (it < 0) QUALITIES.size else it }

    companion object {
        /** Best first, as the filter shows them. */
        val QUALITIES = listOf("4K", "1440p", "1080p", "720p", "SD")

        private val k4 = Regex("""\b(2160p|4k|uhd)\b""", RegexOption.IGNORE_CASE)
        private val p1440 = Regex("""\b1440p\b""", RegexOption.IGNORE_CASE)
        private val p1080 = Regex("""\b(1080p|1080i|fhd)\b""", RegexOption.IGNORE_CASE)
        private val p720 = Regex("""\b720p\b""", RegexOption.IGNORE_CASE)
        private val sd = Regex("""\b(480p|576p|360p|sd|dvdrip|dvd)\b""", RegexOption.IGNORE_CASE)
        // "HDRip" is an ordinary SD rip, not HDR: the word boundary keeps it out.
        private val dv = Regex("""\b(dv|dovi|dolby[ ._-]?vision)\b""", RegexOption.IGNORE_CASE)
        private val hdr10p = Regex("""\bhdr10(\+|plus)""", RegexOption.IGNORE_CASE)
        private val hdr = Regex("""\bhdr(10)?\b""", RegexOption.IGNORE_CASE)
        private val size = Regex("""(\d+(?:[.,]\d+)?)\s*(TB|GB|MB)\b""", RegexOption.IGNORE_CASE)
        private val seeds = Regex("""(?:👤|seeds?:?|seeders?:?)\s*(\d+)""", RegexOption.IGNORE_CASE)

        fun of(s: Stream): SourceInfo {
            val text = listOfNotNull(s.name, s.description, s.filename).joinToString(" ").replace('\n', ' ')
            val quality = when {
                k4.containsMatchIn(text) -> "4K"
                p1440.containsMatchIn(text) -> "1440p"
                p1080.containsMatchIn(text) -> "1080p"
                p720.containsMatchIn(text) -> "720p"
                sd.containsMatchIn(text) -> "SD"
                else -> null
            }
            val hdrType = when {
                dv.containsMatchIn(text) -> "DV"
                hdr10p.containsMatchIn(text) -> "HDR10+"
                hdr.containsMatchIn(text) -> "HDR"
                else -> null
            }
            val bytes = s.videoSize ?: size.find(text)?.let { m ->
                val n = m.groupValues[1].replace(',', '.').toDoubleOrNull() ?: return@let null
                (n * when (m.groupValues[2].uppercase(Locale.ROOT)) { "TB" -> 1e12; "GB" -> 1e9; else -> 1e6 }).toLong()
            }
            return SourceInfo(quality, hdrType, bytes, seeds.find(text)?.groupValues?.get(1)?.toIntOrNull())
        }

        /** "12.3 GB" / "850 MB". */
        fun formatSize(bytes: Long): String =
            if (bytes >= 1_000_000_000) String.format(Locale.US, "%.1f GB", bytes / 1e9) else "${bytes / 1_000_000} MB"

        /** Whether this screen can show HDR. On ones that can't (like a 2011 TV) HDR sources look dark and washed out. */
        fun screenShowsHdr(context: Context): Boolean {
            val display = context.getSystemService(DisplayManager::class.java)?.getDisplay(Display.DEFAULT_DISPLAY) ?: return true
            @Suppress("DEPRECATION")
            val types = display.hdrCapabilities?.supportedHdrTypes ?: return false
            return types.isNotEmpty()
        }
    }
}

/** How the sources list is sorted. */
enum class SourceSort(val label: String) {
    Best("Best match"), Smallest("Smallest first"), Largest("Largest first"), Seeders("Most seeders");

    fun apply(list: List<Pair<Stream, SourceInfo>>): List<Pair<Stream, SourceInfo>> = when (this) {
        Best -> list
        // Unknown sizes go last either way.
        Smallest -> list.sortedWith(compareBy({ it.second.sizeBytes == null }, { it.second.sizeBytes ?: 0 }))
        Largest -> list.sortedWith(compareBy({ it.second.sizeBytes == null }, { -(it.second.sizeBytes ?: 0) }))
        Seeders -> list.sortedWith(compareBy({ it.second.seeders == null }, { -(it.second.seeders ?: 0) }))
    }
}
