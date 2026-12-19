// Store-only updates. No externally supplied APK, intent or file path.
package dev.miranda.updatekit

import android.app.Activity
import android.content.Intent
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
    private var pending: MethodChannel.Result? = null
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
        manager?.unregisterListener(listener)
        manager = null
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onAttachedToActivity(newBinding: ActivityPluginBinding) {
        binding = newBinding
        newBinding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        binding?.removeActivityResultListener(this)
        binding = null
    }

    override fun onReattachedToActivityForConfigChanges(newBinding: ActivityPluginBinding) =
        onAttachedToActivity(newBinding)

    override fun onDetachedFromActivity() {
        onDetachedFromActivityForConfigChanges()
        val reply = pending
        pending = null
        reply?.error("detached", "Activity closed during update", null)
    }

    override fun onActivityResult(request: Int, code: Int, data: Intent?): Boolean {
        if (request != requestCode) return false
        val reply = pending ?: return false
        pending = null
        when (code) {
            Activity.RESULT_OK -> reply.success(true)
            Activity.RESULT_CANCELED -> reply.success(false)
            else -> reply.error("play_flow", "Google Play could not start the update", code)
        }
        return true
    }

    override fun onMethodCall(call: MethodCall, reply: MethodChannel.Result) {
        val play = manager ?: return reply.error("detached", "Engine is detached", null)
        if (call.method !in listOf("check", "start", "complete")) return reply.notImplemented()
        if (pending != null && call.method != "check") return reply.error("busy", "Play is open", null)
        // Play requires a fresh, single-use AppUpdateInfo for every attempt.
        play.appUpdateInfo.addOnSuccessListener { info ->
            if (manager !== play) {
                reply.error("detached", "Engine changed", null)
                return@addOnSuccessListener
            }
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
                    if (!ready) reply.error("not_ready", "Download is incomplete", null)
                    else if (call.argument<String>("version") != info.availableVersionCode().toString()) {
                        reply.error("unavailable", "Downloaded version changed", null)
                    } else play.completeUpdate()
                        .addOnSuccessListener { reply.success(true) }
                        .addOnFailureListener { reply.error("complete", it.message, null) }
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
                        reply.error("unavailable", "Refresh the Play offer", null)
                    } else start(play, info, type, reply)
                }
            }
        }.addOnFailureListener { reply.error("play", it.message, null) }
    }

    private fun start(play: AppUpdateManager, info: AppUpdateInfo, type: Int, reply: MethodChannel.Result) {
        val activity = binding?.activity ?: return reply.error("detached", "No activity", null)
        if (pending != null) return reply.error("busy", "Play is open", null)
        pending = reply
        try {
            if (play.startUpdateFlowForResult(info, activity, AppUpdateOptions.newBuilder(type).build(),
                    requestCode)) return
            pending = null
            reply.error("play_flow", "Play declined to open the update", null)
        } catch (error: Exception) {
            pending = null
            reply.error("play_flow", error.message, null)
        }
    }
}
