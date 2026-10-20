package com.malick.antenna.home

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ResolveInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** An app on the home screen: its banner (or icon on a tinted tile) and the colour its glow takes. */
data class TvApp(
    val pkg: String,
    val component: ComponentName,
    val label: String,
    /** A 16:9 banner when the app has one; otherwise its square icon. */
    val image: ImageBitmap?,
    val isBanner: Boolean,
    val tint: Color,
)

/**
 * The apps the TV can open, plus your arrangement: which ones sit in the top row (the dock), the order of the rest,
 * and which are hidden. Kept in preferences on the box.
 */
class AppStore(private val context: Context) {
    private val prefs = context.getSharedPreferences("home", Context.MODE_PRIVATE)
    private val cache = HashMap<String, Pair<Long, TvApp>>()

    var apps by mutableStateOf<List<TvApp>>(emptyList()); private set
    var dock by mutableStateOf(prefs.getString("dock", null)?.split(',')?.filter { it.isNotEmpty() } ?: DEFAULT_DOCK); private set
    var order by mutableStateOf(prefs.getString("order", "")!!.split(',').filter { it.isNotEmpty() }); private set
    var hidden by mutableStateOf(prefs.getString("hidden", "")!!.split(',').filter { it.isNotEmpty() }.toSet()); private set

    val dockApps: List<TvApp> get() = dock.mapNotNull { p -> apps.firstOrNull { it.pkg == p } }
    /** Everything else, in your order first, then new apps alphabetically, with the Play Store at the end. */
    val gridApps: List<TvApp>
        get() {
            val rest = apps.filter { it.pkg !in dock && it.pkg !in hidden }
            val known = order.mapNotNull { p -> rest.firstOrNull { it.pkg == p } }
            val fresh = rest.filter { it.pkg !in order }.sortedWith(compareBy({ it.pkg == PLAY_STORE }, { it.label.lowercase() }))
            return known + fresh
        }
    val hiddenApps: List<TvApp> get() = apps.filter { it.pkg in hidden }

    suspend fun reload() {
        val list = withContext(Dispatchers.Default) { load() }
        apps = list
    }

    private fun load(): List<TvApp> {
        val pm = context.packageManager
        fun query(category: String): List<ResolveInfo> =
            pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(category), 0)
        // TV apps first (they have banners); phone-style apps only when they have no TV entry.
        val seen = HashSet<String>()
        // Phone-style entries only for apps you installed (system ones are settings pages like "Third-party notices").
        val phoneApps = query(Intent.CATEGORY_LAUNCHER).filter { it.activityInfo.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_SYSTEM == 0 }
        val infos = (query(Intent.CATEGORY_LEANBACK_LAUNCHER) + phoneApps)
            .filter { it.activityInfo.packageName != context.packageName && seen.add(it.activityInfo.packageName) }
        return infos.mapNotNull { info ->
            val pkg = info.activityInfo.packageName
            val updated = runCatching { pm.getPackageInfo(pkg, 0).lastUpdateTime }.getOrDefault(0L)
            cache[pkg]?.takeIf { it.first == updated }?.second ?: runCatching {
                val banner = info.activityInfo.loadBanner(pm) ?: info.activityInfo.applicationInfo.loadBanner(pm)
                val drawable = banner ?: info.loadIcon(pm)
                val bitmap = drawable?.let { if (banner != null) render(it, 480, 270) else render(it, 192, 192) }
                TvApp(pkg, ComponentName(pkg, info.activityInfo.name), info.loadLabel(pm).toString(), bitmap?.asImageBitmap(),
                    banner != null, bitmap?.let(::dominant) ?: Color(0xFF3A3F4B))
            }.getOrNull()?.also { cache[pkg] = updated to it }
        }
    }

    // ---- Your arrangement

    fun addToDock(pkg: String) = saveDock((dock - pkg) + pkg)
    fun removeFromDock(pkg: String) = saveDock(dock - pkg)

    /** Moves an app one place left (-1) or right (+1), in the dock or the grid. */
    fun move(pkg: String, by: Int) {
        if (pkg in dock) {
            saveDock(dock.toMutableList().also { swap(it, it.indexOf(pkg), by) })
        } else {
            val current = gridApps.map { it.pkg }.toMutableList()
            swap(current, current.indexOf(pkg), by)
            order = current
            prefs.edit().putString("order", current.joinToString(",")).apply()
        }
    }

    fun hide(pkg: String) {
        if (pkg in dock) saveDock(dock - pkg)
        hidden = hidden + pkg
        prefs.edit().putString("hidden", hidden.joinToString(",")).apply()
    }

    fun unhide(pkg: String) {
        hidden = hidden - pkg
        prefs.edit().putString("hidden", hidden.joinToString(",")).apply()
    }

    private fun swap(list: MutableList<String>, i: Int, by: Int) {
        val j = i + by
        if (i < 0 || j !in list.indices) return
        list[i] = list[j].also { list[j] = list[i] }
    }

    private fun saveDock(v: List<String>) {
        dock = v
        prefs.edit().putString("dock", v.joinToString(",")).apply()
    }

    fun launch(app: TvApp) {
        val pm = context.packageManager
        val intent = pm.getLeanbackLaunchIntentForPackage(app.pkg) ?: pm.getLaunchIntentForPackage(app.pkg)
            ?: Intent(Intent.ACTION_MAIN).setComponent(app.component)
        runCatching { context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    companion object {
        val DEFAULT_DOCK = listOf("com.malick.antenna.tv", "com.google.android.youtube.tv")
        const val PLAY_STORE = "com.android.vending"

        private fun render(d: Drawable, w: Int, h: Int): Bitmap {
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            d.setBounds(0, 0, w, h)
            d.draw(Canvas(bmp))
            return bmp
        }

        /** The banner's most colourful average, for the glow behind its name. */
        private fun dominant(b: Bitmap): Color {
            val small = Bitmap.createScaledBitmap(b, 12, 7, true)
            var r = 0f; var g = 0f; var bl = 0f; var weight = 0f
            for (x in 0 until small.width) for (y in 0 until small.height) {
                val p = small.getPixel(x, y)
                val a = (p ushr 24) / 255f
                val pr = (p shr 16 and 0xFF) / 255f; val pg = (p shr 8 and 0xFF) / 255f; val pb = (p and 0xFF) / 255f
                val sat = maxOf(pr, pg, pb) - minOf(pr, pg, pb)
                val w = a * (0.15f + sat)
                r += pr * w; g += pg * w; bl += pb * w; weight += w
            }
            if (weight <= 0f) return Color(0xFF3A3F4B)
            val hsv = FloatArray(3)
            android.graphics.Color.RGBToHSV((r / weight * 255).toInt(), (g / weight * 255).toInt(), (bl / weight * 255).toInt(), hsv)
            hsv[1] = (hsv[1] * 1.3f).coerceIn(0.25f, 0.9f)
            hsv[2] = hsv[2].coerceIn(0.55f, 0.95f)
            return Color(android.graphics.Color.HSVToColor(hsv))
        }
    }
}

/** Installed apps come and go; the home screen follows. */
fun packageChangeFilter() = android.content.IntentFilter().apply {
    addAction(Intent.ACTION_PACKAGE_ADDED)
    addAction(Intent.ACTION_PACKAGE_REMOVED)
    addAction(Intent.ACTION_PACKAGE_CHANGED)
    addAction(Intent.ACTION_PACKAGE_REPLACED)
    addDataScheme("package")
}
