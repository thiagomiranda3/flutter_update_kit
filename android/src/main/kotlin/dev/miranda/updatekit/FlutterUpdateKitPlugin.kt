// Store-only updates. No externally supplied APK, intent or file path.
package dev.miranda.updatekit

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.google.android.play.core.appupdate.AppUpdateInfo
import com.google.android.play.core.appupdate.AppUpdateManager
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.InstallStateUpdatedListener
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.InstallStatus
import com.google.android.play.core.install.model.UpdateAvailability
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

class FlutterUpdateKitPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener {
    private var manager: AppUpdateManager? = null
    private var binding: ActivityPluginBinding? = null
    private var channel: MethodChannel? = null
    private val requests = PlayRequests<MethodChannel.Result>()
    private val main = Handler(Looper.getMainLooper())
    private val lookups = PlayLookups<MethodChannel.Result>(
        schedule = { main.postDelayed(it, 30_000L) },
        cancel = { main.removeCallbacks(it) },
    )
    private val requestCode = 0x5521
    private val listener = InstallStateUpdatedListener { state ->
        channel?.invokeMethod("progress", mapOf(
            "phase" to phase(state.installStatus()),
            "bytes" to state.bytesDownloaded(),
            "total" to state.totalBytesToDownload(),
            "error" to state.installErrorCode()
        ))
    }

    private fun phase(status: Int) = when (status) {
        InstallStatus.DOWNLOADED -> "ready"
        InstallStatus.DOWNLOADING, InstallStatus.PENDING -> "downloading"
        InstallStatus.INSTALLING -> "installing"
        InstallStatus.CANCELED -> "cancelled"
        InstallStatus.FAILED -> "failed"
        InstallStatus.INSTALLED -> "installed"
        else -> "idle"
    }

    override fun onAttachedToEngine(engine: FlutterPlugin.FlutterPluginBinding) {
        manager = AppUpdateManagerFactory.create(engine.applicationContext)
        channel = MethodChannel(engine.binaryMessenger, "flutter_update_kit/store").also {
            it.setMethodCallHandler(this)
        }
        manager?.registerListener(listener)
    }

    override fun onDetachedFromEngine(engine: FlutterPlugin.FlutterPluginBinding) {
        onDetachedFromActivity()
        lookups.detach().forEach {
            it.error("detached", "Engine closed during Play lookup", null)
        }
        manager?.unregisterListener(listener)
        manager = null
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onAttachedToActivity(newBinding: ActivityPluginBinding) {
        binding = newBinding
        newBinding.addActivityResultListener(this)
    }

    private fun detach(rotating: Boolean) {
        binding?.removeActivityResultListener(this)
        binding = null
        requests.detach(rotating)?.let {
            lookups.finish(it)
            it.error("detached", "Activity closed during update", null)
        }
    }

    override fun onDetachedFromActivityForConfigChanges() = detach(true)

    override fun onReattachedToActivityForConfigChanges(newBinding: ActivityPluginBinding) =
        onAttachedToActivity(newBinding)

    override fun onDetachedFromActivity() = detach(false)

    override fun onActivityResult(request: Int, code: Int, data: Intent?): Boolean {
        if (request != requestCode) return false
        val reply = requests.activityResult() ?: return false
        when (code) {
            Activity.RESULT_OK -> reply.success(true)
            Activity.RESULT_CANCELED -> reply.success(false)
            else -> reply.error("play_flow", "Google Play could not start the update", code)
        }
        return true
    }

    override fun onMethodCall(call: MethodCall, reply: MethodChannel.Result) {
        val play = manager ?: return reply.error("detached", "Engine is detached", null)
        if (call.method == "cancelOpen") {
            call.argument<Int>("request")?.let { token ->
                requests.withdraw(token)?.let {
                    lookups.finish(it)
                    it.success(false)
                }
            }
            return reply.success(null)
        }
        if (call.method !in listOf("check", "start", "complete")) return reply.notImplemented()
        val action = call.method != "check"
        if (action && !requests.reserve(reply, call.argument<Int>("request"))) {
            return reply.error("busy", "Play is open", null)
        }
        fun fail(code: String, message: String?) {
            if (!action || requests.finish(reply) != null) reply.error(code, message, null)
        }
        // Play requires fresh, single-use information. A closed activity
        // or disposed session cannot open Play from a delayed callback.
        val lookup = try {
            play.appUpdateInfo
        } catch (error: Exception) {
            fail("play", error.message)
            return
        }
        lookups.begin(reply) { fail("timeout", "Google Play lookup timed out") }
        lookup.addOnCompleteListener { task ->
            if (!lookups.finish(reply)) return@addOnCompleteListener
            if (action && !requests.awaiting(reply)) return@addOnCompleteListener
            if (manager !== play) {
                fail("detached", "Engine changed")
                return@addOnCompleteListener
            }
            if (!task.isSuccessful) {
                fail("play", task.exception?.message ?: "Google Play lookup cancelled")
                return@addOnCompleteListener
            }
            val activity = binding?.activity
            if (action && (activity == null || activity.isFinishing || activity.isDestroyed)) {
                fail("detached", "No active activity")
                return@addOnCompleteListener
            }
            val info = task.result
            val resume = info.updateAvailability() ==
                UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS
            val available = info.updateAvailability() == UpdateAvailability.UPDATE_AVAILABLE
            val ready = info.installStatus() == InstallStatus.DOWNLOADED
            when (call.method) {
                "check" -> {
                    if (info.updateAvailability() == UpdateAvailability.UNKNOWN && !ready) {
                        reply.error("unknown", "Google Play cannot determine availability", null)
                    } else if (!available && !resume && !ready) {
                        reply.success(null)
                    } else {
                        val downloading = info.installStatus() == InstallStatus.DOWNLOADING
                        reply.success(mapOf(
                            "version" to info.availableVersionCode().toString(),
                            "immediate" to info.isUpdateTypeAllowed(AppUpdateType.IMMEDIATE),
                            "flexible" to info.isUpdateTypeAllowed(AppUpdateType.FLEXIBLE),
                            "resume" to resume, "phase" to phase(info.installStatus()),
                            "priority" to info.updatePriority(),
                            "stalenessDays" to info.clientVersionStalenessDays(),
                            "bytes" to if (downloading) info.bytesDownloaded() else 0L,
                            "total" to if (downloading) info.totalBytesToDownload() else 0L
                        ))
                    }
                }
                "complete" -> {
                    if (!ready) fail("not_ready", "Download is incomplete")
                    else if (call.argument<String>("version") != info.availableVersionCode().toString()) {
                        fail("unavailable", "Downloaded version changed")
                    } else if (requests.dispatch(reply, complete = true)) {
                        try {
                            play.completeUpdate().addOnCompleteListener { completion ->
                                val result = requests.finish(reply)
                                if (completion.isSuccessful) result?.success(true)
                                else result?.error("complete", completion.exception?.message, null)
                            }
                        } catch (error: Exception) {
                            fail("complete", error.message)
                        }
                    }
                }
                "start" -> {
                    val immediate = resume || call.argument<Boolean>("immediate") == true
                    val type = if (immediate) AppUpdateType.IMMEDIATE else AppUpdateType.FLEXIBLE
                    val transferring = info.installStatus() == InstallStatus.DOWNLOADING ||
                        info.installStatus() == InstallStatus.PENDING
                    if ((!available && !resume) || ready || (!resume && transferring) ||
                        info.installStatus() == InstallStatus.INSTALLING ||
                        call.argument<String>("version") != info.availableVersionCode().toString() ||
                        (!resume && !info.isUpdateTypeAllowed(type))) {
                        fail("unavailable", "Refresh the Play offer")
                    } else start(play, info, type, reply)
                }
            }
        }
    }

    private fun start(play: AppUpdateManager, info: AppUpdateInfo, type: Int, reply: MethodChannel.Result) {
        if (!requests.dispatch(reply, complete = false)) return
        val activity = binding?.activity
        if (activity == null) {
            requests.finish(reply)?.error("detached", "No activity", null)
            return
        }
        try {
            if (play.startUpdateFlowForResult(info, activity, AppUpdateOptions.newBuilder(type).build(),
                    requestCode)) return
            requests.finish(reply)?.error("play_flow", "Play declined to open the update", null)
        } catch (error: Exception) {
            requests.finish(reply)?.error("play_flow", error.message, null)
        }
    }
}
