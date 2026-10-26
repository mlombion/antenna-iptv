package com.malick.antenna.home

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log

/**
 * Keeps Chromecast built-in (Google Cast) awake. Google's home screen stays connected to it; with that home screen
 * turned off nothing does, so Android 14 freezes it as an idle background app after a while and phones stop seeing
 * the TV in YouTube, Twitch and every other cast button. Staying connected gives it the home screen's priority.
 */
object CastKeeper {
    private const val TAG = "CastKeeper"
    private val CAST = ComponentName("com.google.android.apps.mediashell", "com.google.android.apps.mediashell.CastReceiverService")

    private var bound = false
    private val handler = Handler(Looper.getMainLooper())

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, service: IBinder?) { Log.i(TAG, "connected to Cast") }
        override fun onServiceDisconnected(name: ComponentName) { Log.i(TAG, "Cast restarted") }
        override fun onNullBinding(name: ComponentName) { Log.i(TAG, "connected to Cast (no binder)") }
        // Cast was updated or force-stopped: connect again once it's back.
        override fun onBindingDied(name: ComponentName) {
            Log.w(TAG, "Cast connection died, reconnecting")
            bound = false
            handler.postDelayed({ keep(appContext ?: return@postDelayed) }, 5_000)
        }
    }
    private var appContext: Context? = null

    fun keep(context: Context) {
        if (bound) return
        val app = context.applicationContext
        appContext = app
        val intent = Intent("com.google.cast.action.BIND").setComponent(CAST)
        bound = runCatching { app.bindService(intent, connection, Context.BIND_AUTO_CREATE) }
            .onFailure { Log.w(TAG, "couldn't connect to Cast", it) }
            .getOrDefault(false)
        // No Chromecast on this box (or it's turned off): nothing to keep.
        if (!bound) runCatching { app.unbindService(connection) }
    }
}
