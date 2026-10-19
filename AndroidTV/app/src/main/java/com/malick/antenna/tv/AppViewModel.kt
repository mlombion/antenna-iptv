package com.malick.antenna.tv

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import android.os.Build
import android.provider.Settings
import androidx.compose.runtime.snapshotFlow
import com.malick.antenna.tv.cast.CastAccount
import com.malick.antenna.tv.cast.CastHandler
import com.malick.antenna.tv.data.AccountInfo
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import com.malick.antenna.tv.data.Channel
import com.malick.antenna.tv.data.EpgState
import com.malick.antenna.tv.data.LiveCategory
import com.malick.antenna.tv.data.Lineup
import com.malick.antenna.tv.data.Programme
import com.malick.antenna.tv.data.SavedAccount
import com.malick.antenna.tv.data.Source
import com.malick.antenna.tv.data.M3uPlaylist
import com.malick.antenna.tv.data.Storage
import com.malick.antenna.tv.data.XtreamClient
import com.malick.antenna.tv.pairing.PairingServer
import com.malick.antenna.tv.player.TvPlayer
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit

enum class Phase { Launching, SignedOut, Connecting, Ready }
enum class Section { Home, Live, Guide, Movies, Favorites, Settings }

data class Schedule(val current: Programme?, val upcoming: List<Programme>, val state: EpgState?) {
    val isLoading get() = state == null || state == EpgState.Loading
}

class AppViewModel(app: Application) : AndroidViewModel(app), CastHandler {
    val storage = Storage(app)
    /** A TV or projector (remote control, big screen) rather than a phone. */
    val isTv = DeviceKind.isTv(app)
    val player = TvPlayer(app)

    var phase by mutableStateOf(Phase.Launching); private set
    var loginError by mutableStateOf<String?>(null)
    var connectStep by mutableStateOf<String?>(null); private set
    /** Every saved source (subscriptions and playlist links) and the one whose channels are showing. */
    var sources by mutableStateOf<List<Source>>(emptyList()); private set
    var source by mutableStateOf<Source?>(null); private set
    /** The subscription on screen (null while a playlist shows), for Play on TV and the phone's status. */
    val account: SavedAccount? get() = source?.takeIf { !it.isPlaylist }?.toAccount()
    var accountInfo by mutableStateOf<AccountInfo?>(null); private set
    private var client: XtreamClient? = null
    private var playlist: M3uPlaylist? = null

    var allCategories by mutableStateOf<List<LiveCategory>>(emptyList()); private set
    var channels by mutableStateOf<List<Channel>>(emptyList()); private set
    private var byCategory: Map<String, List<Channel>> = emptyMap()
    private var byNum: Map<Int, Channel> = emptyMap()
    private var byId: Map<Int, Channel> = emptyMap()

    var section by mutableStateOf(Section.Live)
    var selectedCategory by mutableStateOf(LiveCategory.ALL)
    var selectedChannelId by mutableStateOf<Int?>(null)
    var guideCategory by mutableStateOf<String?>(null)
    var toast by mutableStateOf<String?>(null); private set

    var favorites by mutableStateOf<Set<Int>>(emptySet()); private set
    var recents by mutableStateOf<List<Int>>(emptyList()); private set
    var hideAdult by mutableStateOf(storage.hideAdult)
        private set

    private val epg = mutableStateMapOf<Int, EpgState>()
    private val epgFetchedAt = HashMap<Int, Long>()
    private val epgInFlight = HashSet<Int>()
    private val epgLimit = Semaphore(4)
    var now by mutableStateOf(System.currentTimeMillis()); private set

    var playing by mutableStateOf<Channel?>(null); private set
    var zapList: List<Channel> = emptyList(); private set
    private var zapJob: Job? = null
    private var toastJob: Job? = null

    /** Movies & Series from the user's Stremio account and add-ons. */
    val stremio = StremioModel(app, viewModelScope, storage, ::showToast) { hideAdult }

    /** Phones only: Play on TV, the remote, and which tab shows. */
    val phone by lazy { com.malick.antenna.tv.phone.PhoneModel(this, app, viewModelScope) }

    /** Lets a phone or computer on the same Wi-Fi send the login, so nobody types a password with the remote. */
    val pairing = PairingServer(
        onLogin = { name, server, user, pass -> viewModelScope.launch { login(name, server, user, pass) } },
        onPlaylist = { name, link -> viewModelScope.launch { addPlaylist(name, link) } },
    )

    init {
        com.malick.antenna.tv.player.TimeshiftRecorder.removeLeftovers(app)
        viewModelScope.launch { while (true) { delay(20_000); now = System.currentTimeMillis() } }
        start()
    }

    private fun start() {
        sources = storage.sources
        val active = sources.firstOrNull { it.id == storage.activeSourceId } ?: sources.firstOrNull()
        if (active == null) { phase = Phase.SignedOut; if (isTv) pairing.start(); return }
        viewModelScope.launch { if (!activate(active)) { phase = Phase.SignedOut; if (isTv) pairing.start() } }
    }

    /** Shows a saved source: its saved channel list straight away (refreshed in the background), else a fresh download. */
    private suspend fun activate(src: Source): Boolean {
        if (src.isPlaylist) {
            playlist = M3uPlaylist(src.server); client = null
        } else {
            val base = XtreamClient.normalize(src.server) ?: return false
            client = XtreamClient(base, src.username, src.password); playlist = null
        }
        show(src)
        storage.loadLineup(src)?.let { cached ->
            apply(cached)
            phase = Phase.Ready
            viewModelScope.launch { refresh(silent = true) }
            return true
        }
        phase = Phase.Connecting
        return runCatching { loadCurrent() }
            .onSuccess { apply(it); storage.saveLineup(src, it); phase = Phase.Ready }
            .onFailure { loginError = it.message }
            .isSuccess
    }

    /** Makes [src] the source on screen: its favorites and recents, a clean guide, the first category. */
    private fun show(src: Source) {
        source = src
        storage.activeSourceId = src.id
        favorites = storage.favorites(src)
        recents = storage.recents(src)
        epg.clear(); epgFetchedAt.clear()
        selectedCategory = LiveCategory.ALL
        selectedChannelId = null
        zapList = emptyList()
    }

    /** Switches to another saved source; if it can't be opened, the previous one comes back. */
    fun switchSource(src: Source) {
        if (src.id == source?.id) return
        val previous = source
        stopPlaying()
        stremio.stopPlayback()
        loginError = null
        viewModelScope.launch {
            if (activate(src)) {
                section = Section.Live
                if (!isTv) phone.tab = com.malick.antenna.tv.phone.PhoneTab.Live
                showToast("${src.name} · ${channels.size} channels")
            } else {
                showToast("Couldn't open ${src.name}. ${loginError ?: ""}")
                if (previous != null) activate(previous) else phase = Phase.SignedOut
            }
        }
    }

    /** Adds (or updates) an IPTV subscription and shows it. */
    suspend fun login(name: String, server: String, username: String, password: String) {
        loginError = null
        val base = XtreamClient.normalize(server) ?: run { loginError = "That server URL doesn't look right. It usually looks like http://example.com:8080."; return }
        if (username.isBlank() || password.isBlank()) { loginError = "Enter your username and password."; return }
        val newClient = XtreamClient(base, username.trim(), password.trim())
        phase = Phase.Connecting
        runCatching { load(newClient) }
            .onSuccess { lineup ->
                val existing = sources.firstOrNull { !it.isPlaylist && it.server == base.toString() && it.username == username.trim() }
                val src = Source(existing?.id ?: newSourceId(), Source.XTREAM, name.ifBlank { "My IPTV" }, base.toString(), username.trim(), password.trim())
                client = newClient; playlist = null
                finishAdding(src, lineup)
            }
            .onFailure { loginError = it.message; phase = if (source == null) Phase.SignedOut else Phase.Ready }
    }

    /** Adds (or updates) a playlist link (M3U), like iptv-org's free channels, and shows it. */
    suspend fun addPlaylist(name: String, link: String) {
        loginError = null
        val url = M3uPlaylist.normalize(link) ?: run { loginError = "That doesn't look like a link. It usually starts with http:// or https://."; return }
        val list = M3uPlaylist(url)
        phase = Phase.Connecting
        connectStep = "Downloading the playlist"
        runCatching { list.load() }
            .onSuccess { lineup ->
                connectStep = null
                val existing = sources.firstOrNull { it.isPlaylist && it.server == url }
                val host = runCatching { java.net.URI(url).host }.getOrNull() ?: "Playlist"
                val src = Source(existing?.id ?: newSourceId(), Source.PLAYLIST, name.ifBlank { host }, url)
                playlist = list; client = null
                finishAdding(src, lineup)
            }
            .onFailure { connectStep = null; loginError = it.message; phase = if (source == null) Phase.SignedOut else Phase.Ready }
    }

    private fun newSourceId() = if (sources.isEmpty()) Source.MAIN else java.util.UUID.randomUUID().toString()

    private fun finishAdding(src: Source, lineup: Lineup) {
        stopPlaying()
        sources = sources.filterNot { it.id == src.id } + src
        storage.sources = sources
        storage.saveLineup(src, lineup)
        show(src)
        apply(lineup)
        pairing.stop()
        phase = Phase.Ready
        section = Section.Live
        if (!isTv) phone.tab = com.malick.antenna.tv.phone.PhoneTab.Live
        showToast("${src.name} · ${channels.size} channels")
    }

    /** Opens the add-a-source screen; the current source stays until a new one connects. */
    fun beginAddSource() {
        stopPlaying()
        loginError = null
        phase = Phase.SignedOut
        if (isTv) pairing.start()
    }

    fun cancelAddSource() {
        if (source == null || channels.isEmpty()) return
        pairing.stop()
        loginError = null
        phase = Phase.Ready
    }

    /** Forgets a source (its login, favorites and saved channels). Removing the one on screen shows the next. */
    fun removeSource(src: Source) {
        val wasActive = src.id == source?.id
        if (wasActive) stopPlaying()
        sources = sources.filterNot { it.id == src.id }
        storage.sources = sources
        storage.forget(src)
        if (!wasActive) { showToast("Removed ${src.name}"); return }
        val next = sources.firstOrNull()
        if (next != null) {
            viewModelScope.launch { if (!activate(next)) phase = Phase.SignedOut }
        } else {
            source = null; client = null; playlist = null; accountInfo = null
            storage.activeSourceId = null
            allCategories = emptyList(); channels = emptyList(); reindex()
            epg.clear()
            phase = Phase.SignedOut
            if (isTv) pairing.start()
        }
    }

    /** Removes the source on screen. */
    fun signOut() { source?.let(::removeSource) }

    suspend fun refresh(silent: Boolean) {
        val src = source ?: return
        runCatching { loadCurrent() }
            .onSuccess { if (source?.id == src.id) { apply(it); storage.saveLineup(src, it); if (!silent) showToast("Channels refreshed · ${channels.size} channels") } }
            .onFailure { if (!silent) showToast("Couldn't refresh channels. ${it.message}") }
    }

    /** The channel list of the source on screen, from the subscription or the playlist. */
    private suspend fun loadCurrent(): Lineup {
        client?.let { return load(it) }
        val list = playlist ?: error("No source")
        connectStep = "Downloading the playlist"
        try { return list.load() } finally { connectStep = null }
    }

    private suspend fun load(c: XtreamClient): Lineup {
        connectStep = "Connecting to the server"
        val info = c.authenticate()
        connectStep = "Loading channels"
        val (cats, chans) = viewModelScope.async { c.liveCategories() }.let { cats -> cats.await() to c.liveStreams() }
        connectStep = null
        return Lineup(info, cats, chans, System.currentTimeMillis())
    }

    private fun apply(l: Lineup) {
        accountInfo = l.account
        val known = l.categories.map { it.id }.toSet()
        val cats = l.categories.toMutableList()
        if (l.channels.any { it.categoryId !in known }) cats += LiveCategory("", "Other")
        allCategories = cats
        channels = l.channels.map { if (it.categoryId in known) it else it.copy(categoryId = "") }
        reindex()
        if (selectedChannelId?.let { byId[it] } == null) selectedChannelId = visibleChannels.firstOrNull()?.id
    }

    private fun reindex() {
        byCategory = channels.groupBy { it.categoryId }
        byNum = channels.associateBy { it.num }
        byId = channels.associateBy { it.id }
    }

    // ---- Queries

    val categories: List<LiveCategory> get() = if (hideAdult) allCategories.filterNot { it.isAdult } else allCategories

    fun channelsIn(categoryId: String): List<Channel> = when (categoryId) {
        LiveCategory.ALL -> {
            val hidden = if (hideAdult) allCategories.filter { it.isAdult }.map { it.id }.toSet() else emptySet()
            if (hidden.isEmpty()) channels else channels.filterNot { it.categoryId in hidden }
        }
        LiveCategory.FAVORITES -> channels.filter { it.id in favorites }
        else -> byCategory[categoryId].orEmpty()
    }

    fun categoryName(id: String) = when (id) {
        LiveCategory.ALL -> "All channels"
        LiveCategory.FAVORITES -> "Favorites"
        else -> allCategories.firstOrNull { it.id == id }?.name ?: "Other"
    }

    val visibleChannels: List<Channel> get() = channelsIn(selectedCategory)
    val selectedChannel: Channel? get() = selectedChannelId?.let { byId[it] }
    val favoriteChannels get() = channels.filter { it.id in favorites }
    val recentChannels get() = recents.mapNotNull { byId[it] }
    fun channel(number: Int) = byNum[number]

    fun selectCategory(id: String) {
        selectedCategory = id
        val list = visibleChannels
        if (list.none { it.id == selectedChannelId }) selectedChannelId = list.firstOrNull()?.id
    }

    // ---- Guide

    fun schedule(c: Channel): Schedule {
        val s = epg[c.id]
        if (s !is EpgState.Loaded) return Schedule(null, emptyList(), s)
        val cur = s.list.firstOrNull { it.isOn(now) }
        val after = cur?.end ?: now
        return Schedule(cur, s.list.filter { it.start >= after }, s)
    }

    fun requestEpg(c: Channel) {
        // Playlists don't come with a guide.
        val client = client ?: run { if (epg[c.id] == null) epg[c.id] = EpgState.Unavailable; return }
        val id = c.id
        if (id in epgInFlight) return
        val fetched = epgFetchedAt[id]
        if (fetched != null) {
            val age = System.currentTimeMillis() - fetched
            when (val s = epg[id]) {
                is EpgState.Loaded -> if ((s.list.lastOrNull()?.end ?: 0) > now + 3_600_000 && age < 1_800_000) return
                EpgState.Unavailable -> if (age < 3_600_000) return
                EpgState.Failed -> if (age < 120_000) return
                else -> {}
            }
        }
        epgInFlight += id
        if (epg[id] == null) epg[id] = EpgState.Loading
        viewModelScope.launch {
            val result = epgLimit.withPermit {
                runCatching { client.shortEpg(id) }.fold(
                    onSuccess = { if (it.isEmpty()) EpgState.Unavailable else EpgState.Loaded(it) },
                    onFailure = { EpgState.Failed },
                )
            }
            epgInFlight -= id
            epgFetchedAt[id] = System.currentTimeMillis()
            if (result == EpgState.Failed && epg[id] is EpgState.Loaded) return@launch
            epg[id] = result
        }
    }

    // ---- Favorites

    fun isFavorite(c: Channel) = c.id in favorites

    fun toggleFavorite(c: Channel) {
        favorites = if (c.id in favorites) favorites - c.id else favorites + c.id
        source?.let { storage.setFavorites(it, favorites) }
        showToast(if (c.id in favorites) "Added ${c.displayName} to Favorites" else "Removed ${c.displayName} from Favorites")
    }

    fun setHideAdultCategories(v: Boolean) { hideAdult = v; storage.hideAdult = v }

    // ---- Playback

    private val effectiveFormat: String
        get() {
            val allowed = accountInfo?.formats.orEmpty()
            val wanted = storage.format
            return if (allowed.isEmpty() || wanted in allowed) wanted else if ("m3u8" in allowed) "m3u8" else "ts"
        }

    fun play(c: Channel, list: List<Channel>? = null) {
        zapList = if (list != null && c in list) list else visibleChannels.takeIf { c in it } ?: channelsIn(LiveCategory.ALL)
        tune(c, debounce = false)
    }

    fun zap(delta: Int) {
        val cur = playing ?: return
        if (zapList.isEmpty()) return
        val i = zapList.indexOfFirst { it.id == cur.id }.coerceAtLeast(0)
        tune(zapList[(i + delta + zapList.size) % zapList.size], debounce = true)
    }

    fun tune(number: Int) {
        val c = channel(number) ?: run { showToast("No channel $number"); return }
        if (c !in zapList) zapList = channelsIn(LiveCategory.ALL)
        tune(c, debounce = false)
    }

    private fun tune(c: Channel, debounce: Boolean) {
        stremio.stopPlayback()
        playing = c
        selectedChannelId = c.id
        recents = (listOf(c.id) + recents.filter { it != c.id }).take(20)
        source?.let { storage.setRecents(it, recents) }
        requestEpg(c)
        // Playlist channels play their own address, with the identity their server wants, and no rewind.
        val direct = c.url
        val client = client
        if (direct == null && client == null) return
        val url = direct ?: client!!.streamUrl(c, effectiveFormat)
        val fallback = if (direct != null) null else client!!.streamUrl(c, if (effectiveFormat == "ts") "m3u8" else "ts")
        val rewind = if (direct != null) 0 else storage.rewindMinutes
        zapJob?.cancel()
        player.prepareSwitch()
        if (debounce) {
            // Holding the button flips through channels; only open the one you stop on.
            zapJob = viewModelScope.launch { delay(260); player.load(url, fallback, storage.bufferMs, rewind, c.userAgent, c.referrer) }
        } else {
            player.load(url, fallback, storage.bufferMs, rewind, c.userAgent, c.referrer)
        }
    }

    // ---- Antenna Connect (commands from the phone)

    override fun status(): JSONObject {
        val ch = playing
        val state = when (player.state) {
            TvPlayer.State.Playing -> "playing"
            TvPlayer.State.Opening -> "opening"
            TvPlayer.State.Paused -> "paused"
            is TvPlayer.State.Failed -> "failed"
            TvPlayer.State.Idle -> "idle"
        }
        val name = Settings.Global.getString(getApplication<Application>().contentResolver, "device_name") ?: Build.MODEL
        return JSONObject().put("name", name).put("signedIn", account != null)
            .put("server", account?.server ?: JSONObject.NULL).put("username", account?.username ?: JSONObject.NULL)
            .put("state", state)
            .put("timeline", player.timeline?.let { t ->
                JSONObject().put("startMs", t.start).put("endMs", t.end).put("playheadMs", t.playhead)
                    .put("behindMs", t.behindMs).put("live", !player.isBehindLive)
            } ?: JSONObject.NULL)
            .put("vod", stremio.remoteStatus() ?: JSONObject.NULL)
            .put("stremio", stremio.signedIn)
            .put("pointer", com.malick.antenna.tv.pointer.PointerService.running)
            .put("playing", ch?.let {
                JSONObject().put("streamId", it.id).put("num", it.num).put("name", it.displayName)
                    .put("title", schedule(it).current?.title ?: JSONObject.NULL)
            } ?: JSONObject.NULL)
    }

    override suspend fun castPlay(streamId: Int, account: CastAccount?): String? {
        // Wait for a cold start to finish loading the saved channel list.
        withTimeoutOrNull(20_000) { snapshotFlow { phase }.first { it == Phase.Ready || it == Phase.SignedOut } }
        val current = this.account
        val sameAccount = current != null && (account == null ||
            (XtreamClient.normalize(current.server)?.host == XtreamClient.normalize(account.server)?.host && current.username == account.username))
        if (!sameAccount) {
            val acc = account ?: return "Sign this TV in first."
            // The TV may already have that subscription as another source: switch to it.
            val saved = sources.firstOrNull { !it.isPlaylist && XtreamClient.normalize(it.server)?.host == XtreamClient.normalize(acc.server)?.host && it.username == acc.username }
            if (saved != null) {
                stopPlaying()
                if (!activate(saved)) return loginError ?: "The TV couldn't open that subscription."
            } else {
                val password = acc.password ?: return "This TV is signed in to a different subscription."
                login(acc.name, acc.server, acc.username, password)
                if (phase != Phase.Ready) return loginError ?: "The TV couldn't sign in."
            }
        }
        val ch = byId[streamId] ?: run {
            refresh(silent = true)
            byId[streamId]
        } ?: return "That channel isn't in the TV's channel list."
        play(ch)
        showToast("Playing from your phone")
        return null
    }

    /** A playlist channel sent from a phone or Mac: an address the TV plays itself, whatever source is showing. */
    override suspend fun castDirect(body: JSONObject): String? {
        val url = body.optString("url").ifEmpty { return "Missing channel" }
        val name = body.optString("name").ifEmpty { "Channel" }
        withTimeoutOrNull(20_000) { snapshotFlow { phase }.first { it == Phase.Ready || it == Phase.SignedOut } }
        stremio.stopPlayback()
        val (clean, quality) = Channel.clean(name)
        val ch = byId.values.firstOrNull { it.url == url } ?: Channel(
            (url.hashCode() and 0x7FFFFFFF), 0, name, clean, quality, body.optString("logo").ifEmpty { null }, "", null, url,
            body.optString("userAgent").ifEmpty { null }, body.optString("referrer").ifEmpty { null },
        )
        play(ch, listOf(ch))
        showToast("Playing from your phone")
        return null
    }

    override suspend fun castStremio(body: JSONObject): String? {
        withTimeoutOrNull(20_000) { snapshotFlow { phase }.first { it == Phase.Ready || it == Phase.SignedOut } }
        if (phase != Phase.Ready) return "Sign the TV in to your IPTV subscription first."
        stopPlaying()
        val error = stremio.playFromRemote(body)
        if (error == null) showToast("Playing from your phone")
        return error
    }

    override fun command(action: String, args: JSONObject) {
        if (action !in setOf("volumeUp", "volumeDown", "mute") && stremio.remoteCommand(action, args)) return
        val audio = getApplication<Application>().getSystemService(android.media.AudioManager::class.java)
        val stream = android.media.AudioManager.STREAM_MUSIC
        val show = android.media.AudioManager.FLAG_SHOW_UI
        when (action) {
            "stop" -> stopPlaying()
            "pause" -> player.togglePause()
            "next" -> zap(1)
            "previous" -> zap(-1)
            "back10" -> player.seekBy(-10_000)
            "fwd10" -> player.seekBy(10_000)
            "back30" -> player.seekBy(-30_000)
            "fwd30" -> player.seekBy(30_000)
            "live" -> player.goLive()
            "seekTo" -> args.optLong("time").takeIf { it > 0 }?.let(player::seekTo)
            "volumeUp" -> audio.adjustStreamVolume(stream, android.media.AudioManager.ADJUST_RAISE, show)
            "volumeDown" -> audio.adjustStreamVolume(stream, android.media.AudioManager.ADJUST_LOWER, show)
            "mute" -> audio.adjustStreamVolume(stream, android.media.AudioManager.ADJUST_TOGGLE_MUTE, show)
        }
    }

    fun programmes(c: Channel): List<Programme> = (epg[c.id] as? EpgState.Loaded)?.list.orEmpty()

    fun stopPlaying() {
        zapJob?.cancel()
        player.stop()
        playing = null
    }

    fun showToast(text: String) {
        toast = text
        toastJob?.cancel()
        toastJob = viewModelScope.launch { delay(2500); toast = null }
    }

    override fun onCleared() {
        if (!isTv) phone.release()
        stremio.release()
        player.release()
        pairing.stop()
    }
}
