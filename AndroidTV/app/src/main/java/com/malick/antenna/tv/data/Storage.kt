package com.malick.antenna.tv.data

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKeys
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class SavedAccount(val name: String, val server: String, val username: String, val password: String)

/**
 * Where channels come from: an IPTV subscription (Xtream Codes) or a playlist link (M3U), such as iptv-org's free
 * channels. Several can be saved; each keeps its own channel list and favorites.
 */
data class Source(val id: String, val kind: String, val name: String, val server: String, val username: String = "", val password: String = "") {
    val isPlaylist get() = kind == PLAYLIST
    /** The first subscription keeps the storage names it had before there were several sources. */
    val suffix get() = if (id == MAIN) "" else "-$id"
    val host: String get() = runCatching { java.net.URI(server).host }.getOrNull() ?: server
    fun toAccount() = SavedAccount(name, server, username, password)

    fun toJson(): JSONObject = JSONObject().put("id", id).put("kind", kind).put("name", name).put("server", server)
        .put("username", username).put("password", password)

    companion object {
        const val MAIN = "main"
        const val XTREAM = "xtream"
        const val PLAYLIST = "playlist"
        /** iptv-org's public playlist of free, legally shared channels. */
        const val FREE_CHANNELS = "https://iptv-org.github.io/iptv/index.m3u"

        fun parse(o: JSONObject) = Source(o.optString("id"), o.optString("kind", XTREAM), o.optString("name"), o.optString("server"),
            o.optString("username"), o.optString("password"))
    }
}

/** Login in encrypted storage (backed by the Android Keystore); favorites and settings in plain preferences. */
class Storage(context: Context) {
    private val secure: SharedPreferences = EncryptedSharedPreferences.create(
        "antenna_secure",
        MasterKeys.getOrCreate(MasterKeys.AES256_GCM_SPEC),
        context,
        EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
        EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
    )
    private val prefs: SharedPreferences = context.getSharedPreferences("antenna", Context.MODE_PRIVATE)
    private val filesDir = context.filesDir
    private val stremioDir = File(context.filesDir, "stremio").apply { mkdirs() }

    var account: SavedAccount?
        get() {
            val server = secure.getString("server", null) ?: return null
            return SavedAccount(
                secure.getString("name", "My IPTV") ?: "My IPTV", server,
                secure.getString("username", "") ?: "", secure.getString("password", "") ?: "",
            )
        }
        set(value) {
            secure.edit().apply {
                if (value == null) { remove("name"); remove("server"); remove("username"); remove("password") } else {
                    putString("name", value.name); putString("server", value.server)
                    putString("username", value.username); putString("password", value.password)
                }
            }.apply()
        }

    /** Every saved source, in encrypted storage (subscriptions include their password). The single account of
     *  older versions becomes the first one. */
    var sources: List<Source>
        get() {
            val raw = secure.getString("sources", null)
            if (raw != null) {
                val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()
                return (0 until arr.length()).mapNotNull { arr.optJSONObject(it)?.let(Source::parse) }
            }
            val acc = account ?: return emptyList()
            val migrated = listOf(Source(Source.MAIN, Source.XTREAM, acc.name, acc.server, acc.username, acc.password))
            sources = migrated
            activeSourceId = Source.MAIN
            account = null
            return migrated
        }
        set(v) = secure.edit().putString("sources", JSONArray().apply { v.forEach { put(it.toJson()) } }.toString()).apply()

    var activeSourceId: String?
        get() = prefs.getString("activeSource", null)
        set(v) = prefs.edit().putString("activeSource", v).apply()

    fun favorites(s: Source): Set<Int> = prefs.getStringSet("favorites" + s.suffix, emptySet())!!.mapNotNull { it.toIntOrNull() }.toSet()
    fun setFavorites(s: Source, v: Set<Int>) = prefs.edit().putStringSet("favorites" + s.suffix, v.map { it.toString() }.toSet()).apply()

    fun recents(s: Source): List<Int> = prefs.getString("recents" + s.suffix, "")!!.split(',').mapNotNull { it.toIntOrNull() }
    fun setRecents(s: Source, v: List<Int>) = prefs.edit().putString("recents" + s.suffix, v.joinToString(",")).apply()

    fun forget(s: Source) {
        prefs.edit().remove("favorites" + s.suffix).remove("recents" + s.suffix).apply()
        clearLineup(s)
    }

    var format: String
        get() = prefs.getString("format", "ts")!!
        set(v) = prefs.edit().putString("format", v).apply()

    var hideAdult: Boolean
        get() = prefs.getBoolean("hideAdult", true)
        set(v) = prefs.edit().putBoolean("hideAdult", v).apply()

    var bufferMs: Int
        get() = prefs.getInt("bufferMs", 3000)
        set(v) = prefs.edit().putInt("bufferMs", v).apply()

    /** Minutes of the current channel kept on the box for rewinding. 0 = off. */
    var rewindMinutes: Int
        get() = prefs.getInt("rewindMinutes", 15)
        set(v) = prefs.edit().putInt("rewindMinutes", v).apply()

    // ---- Movies & Series (Stremio)

    /** The Stremio account key from signing in with a code. Never a password. */
    var stremioAuthKey: String?
        get() = secure.getString("stremioAuthKey", null)
        set(v) = secure.edit().apply { if (v == null) remove("stremioAuthKey") else putString("stremioAuthKey", v) }.apply()

    var stremioEmail: String?
        get() = prefs.getString("stremioEmail", null)
        set(v) = prefs.edit().putString("stremioEmail", v).apply()

    /** Language of the last add-on subtitle you picked, offered first next time. */
    /** Stremio's streaming server on the home network (a NAS), e.g. http://192.168.1.50:11470: torrents go through it. */
    var torrentServer: String?
        get() = prefs.getString("torrentServer", null)?.takeIf { it.isNotBlank() }
        set(v) = prefs.edit().putString("torrentServer", v?.trimEnd('/')).apply()

    var subtitleLang: String?
        get() = prefs.getString("subtitleLang", null)
        set(v) = prefs.edit().putString("subtitleLang", v).apply()

    /** The sources list: picture size filter ("4K", "1080p"… or null for all) and sort order. */
    var sourceQuality: String?
        get() = prefs.getString("sourceQuality", null)
        set(v) = prefs.edit().putString("sourceQuality", v).apply()

    var sourceSort: String
        get() = prefs.getString("sourceSort", "Best")!!
        set(v) = prefs.edit().putString("sourceSort", v).apply()

    /** Show HDR sources: null follows the screen (hidden on screens that can't show HDR). */
    var showHdr: Boolean?
        get() = if (prefs.contains("showHdr")) prefs.getBoolean("showHdr", true) else null
        set(v) = prefs.edit().apply { if (v == null) remove("showHdr") else putBoolean("showHdr", v) }.apply()

    /** Last source played per title, so Resume and the next episode can reuse it. */
    var lastStreams: String
        get() = prefs.getString("lastStreams", "{}")!!
        set(v) = prefs.edit().putString("lastStreams", v).apply()

    fun readStremio(name: String): String? = runCatching { File(stremioDir, name).readText() }.getOrNull()
    fun writeStremio(name: String, text: String) = runCatching { File(stremioDir, name).writeText(text) }
    fun clearStremio() { stremioDir.listFiles()?.forEach { it.delete() } }

    private fun lineupFile(s: Source) = File(filesDir, "lineup${s.suffix}.json")
    fun loadLineup(s: Source): Lineup? = runCatching { lineupFromJson(lineupFile(s).readText()) }.getOrNull()
    fun saveLineup(s: Source, l: Lineup) = runCatching { lineupFile(s).writeText(l.toJson()) }
    fun clearLineup(s: Source) = lineupFile(s).delete()
}
