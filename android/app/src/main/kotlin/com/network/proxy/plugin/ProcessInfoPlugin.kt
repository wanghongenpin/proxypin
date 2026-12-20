package com.network.proxy.plugin

import com.network.proxy.vpn.util.ProcessInfoManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Provides app attribution (icon + package name) and original destination lookup
 * for both VPN mode and Root mode.
 */
class ProcessInfoPlugin : AndroidFlutterPlugin() {
    private val processInfoManager = ProcessInfoManager.instance
    private val ioScope = CoroutineScope(Dispatchers.IO)

    companion object {
        const val CHANNEL = "com.proxy/processInfo"
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        super.onAttachedToActivity(binding)
        processInfoManager.activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        processInfoManager.activity = null
        super.onDetachedFromActivity()
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        processInfoManager.appContext = binding.applicationContext
        val channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getProcessByPort" -> {
                    val host = call.argument<String>("host")
                    val port = call.argument<Int>("port")
                    if (port != null) {
                        ioScope.launch {
                            val appInfo = processInfoManager.getProcessInfoByPort(host, port)
                            withContext(Dispatchers.Main) {
                                result.success(appInfo)
                            }
                        }
                    } else {
                        result.error("INVALID_ARGUMENT", "Port is null", null)
                    }
                }

                "getRemoteAddressByPort" -> {
                    val host = call.argument<String>("host")
                    val port = call.argument<Int>("port")
                    if (port != null) {
                        ioScope.launch {
                            val remote = processInfoManager.getRemoteAddressByPort(port, host)
                            withContext(Dispatchers.Main) {
                                result.success(remote)
                            }
                        }
                    } else {
                        result.error("INVALID_ARGUMENT", "Port is null", null)
                    }
                }

                "removePort" -> {
                    val host = call.argument<String>("host")
                    val port = call.argument<Int>("port")
                    if (port != null) {
                        processInfoManager.removePort(host, port)
                    }
                    result.success(null)
                }

                else -> {
                    result.notImplemented()
                }
            }
        }
    }
}
