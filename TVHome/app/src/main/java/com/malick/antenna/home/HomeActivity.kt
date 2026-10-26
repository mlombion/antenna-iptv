package com.malick.antenna.home

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * The TV's home screen, in the spirit of Apple TV: black, a large thin clock, the apps you use most in a glassy
 * top row, everything else in a grid below. Hold OK on an app to move it, put it in the top row or hide it.
 */
class HomeActivity : ComponentActivity() {
    private lateinit var store: AppStore
    /** Bumped when Home is pressed while already home: back to the top row. */
    private val homeTicks = mutableIntStateOf(0)
    private val packages = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { reloadSoon() }
    }
    private var reload: (() -> Unit)? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store = AppStore(this)
        CastKeeper.keep(this)
        setContent {
            val scope = rememberCoroutineScope()
            reload = { scope.launch { store.reload() } }
            // onStart ran before this screen existed: load the apps now.
            LaunchedEffect(Unit) { store.reload() }
            HomeScreen(store, homeTicks.intValue, openSettings = {
                runCatching { startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            }, appInfo = { app ->
                runCatching {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${app.pkg}"))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
            })
        }
    }

    private fun reloadSoon() { reload?.invoke() }

    override fun onStart() {
        super.onStart()
        visible = true
        registerReceiver(packages, packageChangeFilter())
        reloadSoon()
    }

    override fun onStop() {
        visible = false
        runCatching { unregisterReceiver(packages) }
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Home while already home: back to the top row. Coming back from an app is handled on resume instead
        // (the tile you left from), so the two never race for focus.
        // Android pauses the activity before delivering Home, so "still visible" is the test, not "resumed".
        if (visible) homeTicks.intValue++
    }

    /** Between onStart and onStop: true when Home is pressed on the home screen itself. */
    private var visible = false
}

private val Light = FontFamily.SansSerif

@OptIn(ExperimentalFoundationApi::class)
private val NoAutoScroll = object : BringIntoViewSpec {
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float) = 0f
}
private val Ink = Color(0xFFF5F5F7)
private val Dim = Color(0xFF8E8E93)
private val Glass = Color(0x1FFFFFFF)

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun HomeScreen(store: AppStore, homeTicks: Int, openSettings: () -> Unit, appInfo: (TvApp) -> Unit) {
    val scope = rememberCoroutineScope()
    val list = rememberLazyListState()
    val dock = store.dockApps
    val grid = store.gridApps
    val hidden = store.hiddenApps
    val requesters = remember { HashMap<String, FocusRequester>() }
    fun requester(key: String) = requesters.getOrPut(key) { FocusRequester() }
    var focused by remember { mutableStateOf<TvApp?>(null) }
    var lastKey by remember { mutableStateOf<String?>(null) }
    var menuFor by remember { mutableStateOf<TvApp?>(null) }
    var showHidden by remember { mutableStateOf(false) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { now = System.currentTimeMillis(); delay(10_000) } }

    fun focusTop() {
        scope.launch { list.animateScrollToItem(0) }
        dock.firstOrNull()?.let { lastKey = "d:" + it.pkg; runCatching { requester("d:" + it.pkg).requestFocus() } }
    }

    // Coming back from an app: the tile you left from.
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) scope.launch {
                delay(60)
                // Only tiles still on screen (an app may have been hidden or uninstalled meanwhile).
                val key = lastKey?.takeIf { k -> (dock + grid).any { k.endsWith(":" + it.pkg) } }
                if (key == null || runCatching { requester(key).requestFocus() }.isFailure) focusTop()
            }
        }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }
    LaunchedEffect(homeTicks) { if (homeTicks > 0) focusTop() }
    LaunchedEffect(dock.isNotEmpty()) { if (lastKey == null && dock.isNotEmpty()) { delay(80); focusTop() } }
    BackHandler(enabled = menuFor == null && !showHidden) { focusTop() }

    val tint by animateColorAsState(focused?.tint ?: Color(0xFF2C3A55), tween(700), label = "glow")

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        // Ambient glow in the colour of the app in focus.
        Canvas(Modifier.fillMaxSize()) {
            drawRect(Brush.radialGradient(listOf(tint.copy(alpha = 0.30f), Color.Transparent),
                center = Offset(size.width * 0.16f, size.height * 0.70f), radius = size.width * 0.62f))
            drawRect(Brush.radialGradient(listOf(tint.copy(alpha = 0.10f), Color.Transparent),
                center = Offset(size.width * 0.95f, size.height * 0.05f), radius = size.width * 0.45f))
        }

        // Scrolling is ours alone (top row → top of the page, grid row → that row near the top), so nothing jumps.
        CompositionLocalProvider(LocalBringIntoViewSpec provides NoAutoScroll) {
        LazyColumn(state = list, modifier = Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 80.dp)) {
            item(key = "header") {
                Box(Modifier.fillMaxWidth().height(440.dp)) {
                    Column(Modifier.padding(start = 64.dp, top = 40.dp)) {
                        Text(clock(now), color = Ink, fontSize = 68.sp, fontWeight = FontWeight.Thin, fontFamily = Light, letterSpacing = (-1).sp)
                        Text(date(now), color = Dim, fontSize = 18.sp, fontWeight = FontWeight.Light, fontFamily = Light)
                    }
                    Pill("Settings", Modifier.align(Alignment.TopEnd).padding(top = 48.dp, end = 56.dp), onClick = openSettings)
                    Column(Modifier.align(Alignment.BottomStart).padding(start = 64.dp)) {
                        Text(focused?.takeIf { f -> dock.any { it.pkg == f.pkg } }?.label ?: dock.firstOrNull()?.label.orEmpty(),
                            color = Ink, fontSize = 40.sp, fontWeight = FontWeight.Light, fontFamily = Light, maxLines = 1,
                            style = TextStyle(shadow = Shadow(tint.copy(alpha = 0.7f), Offset.Zero, 40f)))
                        Spacer(Modifier.height(18.dp))
                        // The top row, on a slightly lighter glass band.
                        Row(
                            Modifier.clip(RoundedCornerShape(30.dp)).background(Glass).padding(horizontal = 22.dp, vertical = 20.dp),
                            horizontalArrangement = Arrangement.spacedBy(24.dp),
                        ) {
                            dock.forEach { app ->
                                Tile(app, 224.dp, requester("d:" + app.pkg), onFocus = {
                                    focused = app; lastKey = "d:" + app.pkg
                                    scope.launch { list.animateScrollToItem(0) }
                                }, onClick = { store.launch(app) }, onMenu = { menuFor = app })
                            }
                            if (dock.isEmpty()) Text("Hold OK on an app below to add it here", color = Dim, fontSize = 15.sp,
                                modifier = Modifier.padding(vertical = 40.dp, horizontal = 20.dp))
                        }
                    }
                }
            }
            item(key = "label") {
                Text("Apps", color = Dim, fontSize = 15.sp, fontWeight = FontWeight.Medium,
                    modifier = Modifier.padding(start = 72.dp, top = 30.dp, bottom = 14.dp))
            }
            val rows = (grid.map<TvApp, TvApp?> { it } + if (hidden.isNotEmpty()) listOf(null) else emptyList()).chunked(5)
            itemsIndexed(rows, key = { i, _ -> "row$i" }) { i, row ->
                Row(Modifier.padding(start = 72.dp, bottom = 34.dp), horizontalArrangement = Arrangement.spacedBy(30.dp)) {
                    row.forEach { app ->
                        if (app == null) {
                            HiddenTile(hidden.size, requester("hidden")) { showHidden = true }
                        } else {
                            Tile(app, 152.dp, requester("g:" + app.pkg), showName = true, onFocus = {
                                focused = app; lastKey = "g:" + app.pkg
                                // The row above stays in sight; the first row brings the "Apps" label to the top.
                                scope.launch { list.animateScrollToItem(1 + i) }
                            }, onClick = { store.launch(app) }, onMenu = { menuFor = app })
                        }
                    }
                }
            }
        }

        }

        menuFor?.let { app ->
            val inDock = app.pkg in store.dock
            Menu(app.label, onClose = { menuFor = null }, options = buildList {
                if (inDock) add("Remove from top row" to { store.removeFromDock(app.pkg) })
                else add("Add to top row" to { store.addToDock(app.pkg) })
                add("Move left" to { store.move(app.pkg, -1) })
                add("Move right" to { store.move(app.pkg, 1) })
                add("Hide" to { store.hide(app.pkg) })
                add("App info" to { appInfo(app) })
            })
        }
        if (showHidden) {
            Menu("Hidden apps", onClose = { showHidden = false }, options = hidden.map { app ->
                "Show ${app.label}" to { store.unhide(app.pkg) }
            })
        }
    }
}

/** A banner tile: lifts and glows when focused, name underneath in the grid. Hold OK (or Menu) for options. */
@Composable
private fun Tile(app: TvApp, width: Dp, requester: FocusRequester, showName: Boolean = false,
                 onFocus: () -> Unit, onClick: () -> Unit, onMenu: () -> Unit) {
    var isFocused by remember { mutableStateOf(false) }
    var held by remember { mutableStateOf(false) }
    val scale by animateFloatAsState(if (isFocused) 1.1f else 1f, spring(dampingRatio = 0.62f, stiffness = Spring.StiffnessMediumLow), label = "lift")
    val shape = RoundedCornerShape(width * 0.08f)
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier
                .size(width, width * 9f / 16f)
                .scale(scale)
                .shadow(if (isFocused) 26.dp else 0.dp, shape, ambientColor = Color.Black, spotColor = Color.Black)
                .clip(shape)
                .background(Brush.linearGradient(listOf(app.tint.copy(alpha = 0.55f), app.tint.copy(alpha = 0.25f))))
                .border(if (isFocused) 2.dp else 0.dp, Color.White.copy(alpha = if (isFocused) 0.55f else 0f), shape)
                .focusRequester(requester)
                .onFocusChanged { isFocused = it.isFocused; if (it.isFocused) onFocus() }
                .onPreviewKeyEvent { e ->
                    val select = e.key == Key.DirectionCenter || e.key == Key.Enter || e.key == Key.NumPadEnter
                    when {
                        e.key == Key.Menu && e.type == KeyEventType.KeyUp -> { onMenu(); true }
                        // Holding OK opens the options instead of the app.
                        select && e.type == KeyEventType.KeyDown && e.nativeKeyEvent.repeatCount > 0 -> { if (!held) { held = true; onMenu() }; true }
                        select && e.type == KeyEventType.KeyUp && held -> { held = false; true }
                        else -> false
                    }
                }
                .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = onClick),
            contentAlignment = Alignment.Center,
        ) {
            val img = app.image
            if (img != null && app.isBanner) {
                Image(img, app.label, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            } else {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.padding(horizontal = 14.dp)) {
                    if (img != null) Image(img, null, modifier = Modifier.size(width * 0.26f))
                    Text(app.label, color = Ink, fontSize = (width.value / 11).sp, fontWeight = FontWeight.Medium, maxLines = 2,
                        overflow = TextOverflow.Ellipsis)
                }
            }
            // A soft sheen across the top when lifted.
            if (isFocused) Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.16f), Color.Transparent))))
        }
        if (showName) {
            Text(if (isFocused) app.label else " ", color = Ink, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.width(width).padding(top = 14.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        }
    }
}

@Composable
private fun HiddenTile(count: Int, requester: FocusRequester, onClick: () -> Unit) {
    var isFocused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(12.dp)
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier.size(152.dp, 85.5.dp).scale(if (isFocused) 1.1f else 1f).clip(shape)
                .background(if (isFocused) Color(0x33FFFFFF) else Color(0x14FFFFFF))
                .focusRequester(requester).onFocusChanged { isFocused = it.isFocused }
                .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = onClick),
            contentAlignment = Alignment.Center,
        ) { Text("Hidden ($count)", color = if (isFocused) Ink else Dim, fontSize = 14.sp) }
        Text(" ", fontSize = 14.sp, modifier = Modifier.padding(top = 14.dp))
    }
}

/** A frosted pill button, top right. */
@Composable
private fun Pill(label: String, modifier: Modifier, onClick: () -> Unit) {
    var isFocused by remember { mutableStateOf(false) }
    Box(
        modifier.scale(if (isFocused) 1.08f else 1f).clip(CircleShape)
            .background(if (isFocused) Color(0xF2FFFFFF) else Glass)
            .onFocusChanged { isFocused = it.isFocused }
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null, onClick = onClick)
            .padding(horizontal = 22.dp, vertical = 10.dp),
    ) {
        Text(label, color = if (isFocused) Color.Black else Ink, fontSize = 15.sp, fontWeight = FontWeight.Medium)
    }
}

/** Options for an app: a glass panel in the middle of the screen. */
@Composable
private fun Menu(title: String, onClose: () -> Unit, options: List<Pair<String, () -> Unit>>) {
    val first = remember { FocusRequester() }
    BackHandler(onBack = onClose)
    LaunchedEffect(Unit) { delay(50); runCatching { first.requestFocus() } }
    Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.72f)), contentAlignment = Alignment.Center) {
        Column(
            Modifier.width(360.dp).clip(RoundedCornerShape(28.dp)).background(Color(0xFF1C1C1E)).padding(vertical = 18.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(title, color = Ink, fontSize = 20.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(bottom = 12.dp))
            options.forEachIndexed { i, (label, action) ->
                var isFocused by remember { mutableStateOf(false) }
                Text(label, color = if (isFocused) Color.Black else Ink, fontSize = 17.sp,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 3.dp).fillMaxWidth().clip(RoundedCornerShape(14.dp))
                        .background(if (isFocused) Color(0xF2FFFFFF) else Color.Transparent)
                        .then(if (i == 0) Modifier.focusRequester(first) else Modifier)
                        .onFocusChanged { isFocused = it.isFocused }
                        .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { action(); onClose() }
                        .padding(horizontal = 18.dp, vertical = 12.dp))
            }
        }
    }
}

private fun clock(ms: Long): String = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(ms))
private fun date(ms: Long): String = SimpleDateFormat("EEEE d MMMM", Locale.getDefault()).format(Date(ms))
    .replaceFirstChar { it.titlecase(Locale.getDefault()) }

