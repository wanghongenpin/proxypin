package com.network.proxy.plugin

import android.content.pm.ApplicationInfo
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * 已经安装应用列表
 *
 * @author wanghongen
 */
class InstalledAppsPlugin : AndroidFlutterPlugin() {
    var channel: MethodChannel? = null
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())

    companion object {
        const val CHANNEL = "com.proxy/installedApps"
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)

        channel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInstalledApps" -> {
                    val withIcon = call.argument<Boolean>("withIcon") ?: false
                    val packageNamePrefix = call.argument<String>("packageNamePrefix") ?: ""
                    val includeSystemApps = call.argument<Boolean>("includeSystemApps") ?: false
                    Thread {
                        try {
                            val apps = getInstalledApps(withIcon, packageNamePrefix, includeSystemApps)
                            mainHandler.post { result.success(apps) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("APP_LIST_ERROR", e.message, null) }
                        }
                    }.start()
                }

                "getAppInfo" -> {
                    val packageName = call.argument<String>("packageName") ?: ""
                    if (packageName.isEmpty()) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    Thread {
                        val info = getAppInfo(packageName)
                        mainHandler.post { result.success(info) }
                    }.start()
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun getAppInfo(packageName: String): ProcessInfo? {
        return try {
            val packageManager = activity.packageManager
            val app = packageManager.getApplicationInfo(packageName, 0)
            ProcessInfo.create(packageManager, app, true)
        } catch (_: Exception) {
            null
        }
    }

    private fun isSystemApp(applicationInfo: ApplicationInfo?): Boolean {
        if (applicationInfo == null) return false
        return (applicationInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0
    }

    private fun getInstalledApps(
        withIcon: Boolean,
        packageNamePrefix: String,
        includeSystemApps: Boolean
    ): List<ProcessInfo> {
        val packageManager = activity.packageManager
        var installedApps = packageManager.getInstalledApplications(0)

        if (!includeSystemApps) {
            installedApps =
                installedApps.filter { app -> !isSystemApp(app) }
        }

        if (packageNamePrefix.isNotEmpty()) {
            installedApps = installedApps.filter { app ->
                app.packageName.startsWith(
                    packageNamePrefix.lowercase(Locale.ENGLISH)
                )
            }
        }

        if (withIcon) {
            // 使用线程池并发加载图标，提升性能
            val threadPoolExecutor = Executors.newFixedThreadPool(3)
            return try {
                installedApps.map { app ->
                    val task: Callable<ProcessInfo> = Callable {
                        ProcessInfo.create(packageManager, app, withIcon)
                    }
                    threadPoolExecutor.submit(task)
                }.map { future ->
                    future.get()
                }
            } finally {
                threadPoolExecutor.shutdown()
                threadPoolExecutor.awaitTermination(3, TimeUnit.SECONDS)
            }
        } else {
            // 不需要图标，直接创建ProcessInfo对象
            return installedApps.map { app ->
                ProcessInfo.create(packageManager, app, false)
            }
        }
    }

}
