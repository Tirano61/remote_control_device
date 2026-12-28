package com.example.remote_control_device

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

/**
 * Tells Dart which Balanzas Hook applications are installed, and when that may have changed.
 * Informative only: nothing here authorises, starts or stops anything.
 *
 * It asks about the packages of [HookApplicationPackages] one by one and never lists what else
 * is on the tablet. The queries run on a background queue, so they never hold the main thread
 * that remote control and the screen consent use.
 *
 * Changes come from Android's own broadcasts, watched only while Dart listens. An event is just
 * "something changed": Dart asks again rather than trusting the broadcast.
 */
class ApplicationInventoryChannel(private val context: Context) : EventChannel.StreamHandler {

    private var methods: MethodChannel? = null
    private var changes: EventChannel? = null
    private var receiver: BroadcastReceiver? = null

    fun attachTo(messenger: BinaryMessenger) {
        detach()
        methods = MethodChannel(
            messenger,
            METHOD_CHANNEL_NAME,
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "check" -> result.success(check().map(ApplicationCheck::toMap))
                    else -> result.notImplemented()
                }
            }
        }
        changes = EventChannel(messenger, CHANGES_CHANNEL_NAME).also { it.setStreamHandler(this) }
    }

    fun detach() {
        stopWatching()
        methods?.setMethodCallHandler(null)
        methods = null
        changes?.setStreamHandler(null)
        changes = null
    }

    private fun check(): List<ApplicationCheck> =
        ApplicationCheck.all(HookApplicationPackages.ids) { packageId ->
            val info = context.packageManager.getPackageInfo(packageId, 0)
            @Suppress("DEPRECATION")
            val code =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
                else info.versionCode.toLong()
            InstalledVersion(info.versionName, code)
        }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        stopWatching()
        // Delivered on the main thread, where the sink lives.
        val packageReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (isRelevantChange(
                        action = intent.action,
                        packageId = intent.data?.schemeSpecificPart,
                        replacing = intent.getBooleanExtra(Intent.EXTRA_REPLACING, false),
                    )
                ) {
                    events.success(null)
                }
            }
        }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addAction(Intent.ACTION_PACKAGE_REPLACED)
            addAction(Intent.ACTION_PACKAGE_REMOVED)
            addDataScheme("package")
        }
        try {
            // Protected system broadcasts: NOT_EXPORTED still receives them.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(packageReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(packageReceiver, filter)
            }
            receiver = packageReceiver
        } catch (error: RuntimeException) {
            // Changes are then noticed when the app is opened again or reconnects.
            Log.w(TAG, "cannot watch package changes: ${error.javaClass.simpleName}")
        }
    }

    override fun onCancel(arguments: Any?) = stopWatching()

    private fun stopWatching() {
        val registered = receiver ?: return
        receiver = null
        try {
            context.unregisterReceiver(registered)
        } catch (_: IllegalArgumentException) {
            // Already unregistered.
        }
    }

    companion object {
        const val METHOD_CHANNEL_NAME = "remote_control_device/applications"
        const val CHANGES_CHANNEL_NAME = "remote_control_device/application_changes"
        private const val TAG = "ApplicationInventory"

        /**
         * Whether a package broadcast is about one of ours. The REMOVED that opens an update is
         * not a change: the package comes back at once, and ADDED and REPLACED announce it.
         */
        fun isRelevantChange(action: String?, packageId: String?, replacing: Boolean): Boolean =
            packageId in HookApplicationPackages.ids &&
                !(action == Intent.ACTION_PACKAGE_REMOVED && replacing)
    }
}
