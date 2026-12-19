package com.vetvoice.vetvoice

import android.Manifest
import android.content.pm.PackageManager
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val TAG = "MainActivity"
        private const val CHANNEL = "com.vetvoice.vosk"
        private const val CHANNEL_GIGAAM = "com.vetvoice.gigaam" // 🆕 v1.20.0: офлайн STT GigaAM (Сбер)
        private const val CHANNEL_SCREEN = "com.vetvoice.vetvoice/screen" // Task 282: активный экран
        private const val CHANNEL_SHARE = "com.vetvoice.vetvoice/share" // Task 285: памятка/календарь
        private const val CHANNEL_REMINDERS = "com.vetvoice.vetvoice/reminders" // Task 286: локальные пуши
        private const val CHANNEL_FILES = "com.vetvoice.vetvoice/files" // Task 295: файловый обмен
        private const val REQUEST_OPEN_FILE = 2001
        private const val REQUEST_SAVE_FILE = 2002
        private const val NOTIFICATION_PERMISSION_REQUEST_CODE = 1002
        private const val PERMISSION_REQUEST_CODE = 1001
    }

    private var voskService: VoskWakeWordService? = null
    private var gigaAmService: GigaAmSttService? = null
    private var methodChannel: MethodChannel? = null
    private var gigaAmChannel: MethodChannel? = null
    private var pendingStartAfterPermission = false
    private var pendingGigaAmStartAfterPermission = false
    // Task 295: отложенный ответ Flutter на системный выбор файла (SAF).
    private var pendingFileResult: MethodChannel.Result? = null
    private var pendingSaveContent: String? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)

        // ⚠️ Фикс B-15: раньше было flutterEngine!!.dartExecutor... — если engine
        // вдруг окажется null (теоретически возможно в нестандартных сценариях),
        // приложение упадёт с NPE. Теперь используем безопасный вызов и логируем,
        // если что-то пошло не так.
        val engine = flutterEngine
        if (engine == null) {
            Log.e(TAG, "flutterEngine is null in onCreate — Vosk bridge disabled")
            return
        }
        methodChannel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        voskService = VoskWakeWordService(this)

        // Task 282: «активный экран» на время голосового ввода / wake word.
        // FLAG_KEEP_SCREEN_ON снимается сам при уходе приложения в фон.
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_SCREEN)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setKeepScreenOn" -> {
                        val on = call.arguments as? Boolean ?: false
                        runOnUiThread {
                            if (on) {
                                window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    voskService?.initialize()
                    result.success(null)
                }
                "startListening" -> {
                    val currentState = voskService?.getState()
                    if (currentState == VoskWakeWordService.State.LOADING) {
                        // Модель ещё грузится — запишем что надо стартануть после
                        pendingStartAfterPermission = true
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    if (hasRecordPermission()) {
                        voskService?.startListening()
                    } else {
                        pendingStartAfterPermission = true
                        requestRecordPermission()
                    }
                    result.success(null)
                }
                "stopListening" -> {
                    voskService?.stopListening()
                    result.success(null)
                }
                "getState" -> {
                    result.success(voskService?.getState()?.name ?: "IDLE")
                }
                "dispose" -> {
                    voskService?.dispose()
                    result.success(null)
                }
                "deleteModel" -> {
                    // Task 260: кнопка «Удалить модель» в настройках (~44 МБ)
                    voskService?.deleteModel()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        voskService?.onStateChanged = { state, message ->
            runOnUiThread {
                methodChannel?.invokeMethod("onStateChanged", mapOf("state" to state.name, "message" to message))
            }
        }
        voskService?.onWakeWordDetected = {
            runOnUiThread {
                Log.i(TAG, "🎯 Wake word detected! Sending to Flutter...")
                methodChannel?.invokeMethod("onWakeWordDetected", null)
            }
        }
        voskService?.onPartialResult = { text ->
            runOnUiThread { methodChannel?.invokeMethod("onPartialResult", text) }
        }
        voskService?.onError = { error ->
            runOnUiThread { methodChannel?.invokeMethod("onError", error) }
        }
        voskService?.onDownloadProgress = { downloadedMB, totalMB ->
            runOnUiThread {
                methodChannel?.invokeMethod("onDownloadProgress", mapOf(
                    "downloadedMB" to downloadedMB,
                    "totalMB" to totalMB
                ))
            }
        }
        voskService?.onModelReady = {
            // Если есть отложенный старт после загрузки — запускаем
            if (pendingStartAfterPermission) {
                pendingStartAfterPermission = false
                if (hasRecordPermission()) {
                    voskService?.startListening()
                } else {
                    // Снова запрашиваем микрофон
                    pendingStartAfterPermission = true
                    requestRecordPermission()
                }
            }
        }
        voskService?.onMicReleased = {
            // Пробрасываем событие освобождения микрофона в Dart через MethodChannel
            runOnUiThread {
                Log.d(TAG, "Mic released, sending onMicReleased to Flutter")
                methodChannel?.invokeMethod("onMicReleased", null)
            }
        }

        // Task 285: системные действия без сторонних плагинов --
        // поделиться текстом памятки и добавить напоминание в календарь.
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_SHARE)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "shareText" -> {
                            val text = call.argument<String>("text") ?: ""
                            val intent = android.content.Intent(android.content.Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(android.content.Intent.EXTRA_TEXT, text)
                            }
                            startActivity(android.content.Intent.createChooser(intent, "Отправить памятку"))
                            result.success(true)
                        }
                        "addCalendarEvent" -> {
                            val title = call.argument<String>("title") ?: "ВетВойс"
                            val description = call.argument<String>("description") ?: ""
                            val startMillis = call.argument<Number>("startMillis")?.toLong()
                            if (startMillis == null) {
                                result.error("bad_args", "startMillis is required", null)
                            } else {
                                val begin = java.util.Calendar.getInstance().apply { timeInMillis = startMillis }
                                val end = java.util.Calendar.getInstance().apply {
                                    timeInMillis = startMillis
                                    add(java.util.Calendar.HOUR_OF_DAY, 1)
                                }
                                val intent = android.content.Intent(
                                    android.content.Intent.ACTION_INSERT,
                                    android.provider.CalendarContract.Events.CONTENT_URI
                                ).apply {
                                    putExtra(android.provider.CalendarContract.Events.TITLE, title)
                                    putExtra(android.provider.CalendarContract.Events.DESCRIPTION, description)
                                    putExtra(android.provider.CalendarContract.EXTRA_EVENT_BEGIN_TIME, begin.timeInMillis)
                                    putExtra(android.provider.CalendarContract.EXTRA_EVENT_END_TIME, end.timeInMillis)
                                    putExtra(android.provider.CalendarContract.Events.ALL_DAY, false)
                                }
                                startActivity(intent)
                                result.success(true)
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (t: Throwable) {
                    Log.e(TAG, "Share/calendar intent failed", t)
                    result.error("intent_failed", t.message, null)
                }
            }

        // Task 286: локальные напоминания (пуши) через AlarmManager.
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_REMINDERS)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestPermission" -> {
                        if (android.os.Build.VERSION.SDK_INT >= 33 &&
                            ContextCompat.checkSelfPermission(
                                this, Manifest.permission.POST_NOTIFICATIONS
                            ) != PackageManager.PERMISSION_GRANTED
                        ) {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                NOTIFICATION_PERMISSION_REQUEST_CODE
                            )
                        }
                        result.success(null)
                    }
                    "scheduleReminder" -> {
                        try {
                            val id = call.argument<Int>("id") ?: 1
                            val title = call.argument<String>("title") ?: "ВетВойс"
                            val body = call.argument<String>("body") ?: ""
                            val atMillis = call.argument<Number>("atMillis")?.toLong()
                            if (atMillis == null) {
                                result.error("bad_args", "atMillis is required", null)
                            } else {
                                ReminderReceiver.ensureChannel(this)
                                val intent = android.content.Intent(this, ReminderReceiver::class.java).apply {
                                    putExtra(ReminderReceiver.EXTRA_ID, id)
                                    putExtra(ReminderReceiver.EXTRA_TITLE, title)
                                    putExtra(ReminderReceiver.EXTRA_BODY, body)
                                }
                                val pending = android.app.PendingIntent.getBroadcast(
                                    this, id, intent,
                                    android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                                        android.app.PendingIntent.FLAG_IMMUTABLE
                                )
                                val alarms = getSystemService(android.content.Context.ALARM_SERVICE) as android.app.AlarmManager
                                // Неточный будильник: точные требуют спец-разрешения
                                // (Android 12+), а для напоминания за дни это неважно.
                                alarms.setAndAllowWhileIdle(
                                    android.app.AlarmManager.RTC_WAKEUP, atMillis, pending
                                )
                                Log.i(TAG, "Reminder scheduled #$id at $atMillis")
                                result.success(true)
                            }
                        } catch (t: Throwable) {
                            Log.e(TAG, "scheduleReminder failed", t)
                            result.error("schedule_failed", t.message, null)
                        }
                    }
                    "cancelReminder" -> {
                        val id = call.argument<Int>("id") ?: 1
                        val intent = android.content.Intent(this, ReminderReceiver::class.java)
                        val pending = android.app.PendingIntent.getBroadcast(
                            this, id, intent,
                            android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                                android.app.PendingIntent.FLAG_IMMUTABLE
                        )
                        (getSystemService(android.content.Context.ALARM_SERVICE) as android.app.AlarmManager)
                            .cancel(pending)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // Task 295: файловый обмен без сторонних плагинов -- системный выбор
        // файла (SAF): сохранить текст в выбранный файл и прочитать текст из
        // выбранного файла. Никаких разрешений на хранилище не нужно.
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_FILES)
            .setMethodCallHandler { call, result ->
                if (pendingFileResult != null) {
                    result.error("busy", "Другой выбор файла уже открыт", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "openText" -> {
                        pendingFileResult = result
                        val intent = android.content.Intent(android.content.Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(android.content.Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        startActivityForResult(intent, REQUEST_OPEN_FILE)
                    }
                    "saveText" -> {
                        pendingFileResult = result
                        pendingSaveContent = call.argument<String>("content") ?: ""
                        val intent = android.content.Intent(android.content.Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(android.content.Intent.CATEGORY_OPENABLE)
                            type = call.argument<String>("mime") ?: "text/plain"
                            putExtra(android.content.Intent.EXTRA_TITLE, call.argument<String>("name") ?: "vetvoice.txt")
                        }
                        startActivityForResult(intent, REQUEST_SAVE_FILE)
                    }
                    else -> result.notImplemented()
                }
            }

        // ===== 🆕 v1.20.0: канал офлайн-STT GigaAM =====
        gigaAmService = GigaAmSttService(this)
        gigaAmChannel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_GIGAAM)
        gigaAmChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    gigaAmService?.initialize()
                    result.success(null)
                }
                "startTranscribe" -> {
                    if (hasRecordPermission()) {
                        gigaAmService?.startTranscribe()
                    } else {
                        pendingGigaAmStartAfterPermission = true
                        requestRecordPermission()
                    }
                    result.success(null)
                }
                "stopTranscribe" -> {
                    gigaAmService?.stopTranscribe()
                    result.success(null)
                }
                "getState" -> {
                    result.success(gigaAmService?.getState()?.name ?: "IDLE")
                }
                "isModelDownloaded" -> {
                    result.success(gigaAmService?.isModelDownloaded() == true)
                }
                "dispose" -> {
                    gigaAmService?.dispose()
                    result.success(null)
                }
                "deleteModel" -> {
                    // Task 260: кнопка «Удалить модель» в настройках (~440 МБ)
                    gigaAmService?.deleteModel()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        gigaAmService?.onStateChanged = { state, message ->
            runOnUiThread {
                gigaAmChannel?.invokeMethod("onGigaAmStateChanged", mapOf("state" to state.name, "message" to message))
            }
        }
        gigaAmService?.onResult = { text ->
            runOnUiThread {
                Log.i(TAG, "🎯 GigaAM result: $text")
                gigaAmChannel?.invokeMethod("onGigaAmResult", text)
            }
        }
        gigaAmService?.onError = { error ->
            runOnUiThread { gigaAmChannel?.invokeMethod("onGigaAmError", error) }
        }
        gigaAmService?.onDownloadProgress = { downloadedMB, totalMB ->
            runOnUiThread {
                gigaAmChannel?.invokeMethod("onGigaAmDownloadProgress", mapOf(
                    "downloadedMB" to downloadedMB,
                    "totalMB" to totalMB
                ))
            }
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST_CODE) {
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                if (pendingStartAfterPermission) {
                    pendingStartAfterPermission = false
                    voskService?.startListening()
                }
                if (pendingGigaAmStartAfterPermission) {
                    pendingGigaAmStartAfterPermission = false
                    gigaAmService?.startTranscribe()
                }
            } else {
                runOnUiThread {
                    methodChannel?.invokeMethod("onError", "Разрешение на запись микрофона не получено")
                    gigaAmChannel?.invokeMethod("onGigaAmError", "Разрешение на запись микрофона не получено")
                }
            }
        }
    }

    // Task 295: результат системного выбора файла (SAF) -> отложенный ответ.
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_OPEN_FILE && requestCode != REQUEST_SAVE_FILE) return
        val result = pendingFileResult ?: return
        pendingFileResult = null
        val uri = data?.data
        if (resultCode != android.app.Activity.RESULT_OK || uri == null) {
            pendingSaveContent = null
            result.success(null) // отмена -- не ошибка
            return
        }
        try {
            if (requestCode == REQUEST_OPEN_FILE) {
                val text = contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
                result.success(text)
            } else {
                contentResolver.openOutputStream(uri)?.bufferedWriter()?.use { it.write(pendingSaveContent ?: "") }
                result.success(uri.toString())
            }
        } catch (t: Throwable) {
            Log.e(TAG, "File exchange failed", t)
            result.error("file_failed", t.message, null)
        } finally {
            pendingSaveContent = null
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        // ⚠️ Фикс B-1: полный dispose нативного Vosk-сервиса.
        // Раньше вызывался только stopListening(), что не закрывало Model (~50 МБ в RAM)
        // и не отменяло CoroutineScope — утечка через пересоздание Activity.
        // VoskWakeWordService.dispose() вызывает voskModel?.close() + scope.cancel().
        try {
            voskService?.dispose()
        } catch (e: Exception) {
            Log.w(TAG, "Vosk dispose failed: ${e.message}")
        }
        try {
            gigaAmService?.dispose()
        } catch (e: Exception) {
            Log.w(TAG, "GigaAM dispose failed: ${e.message}")
        }
        methodChannel?.setMethodCallHandler(null)
        gigaAmChannel?.setMethodCallHandler(null)
    }

    private fun hasRecordPermission(): Boolean {
        return ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestRecordPermission() {
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.RECORD_AUDIO), PERMISSION_REQUEST_CODE)
    }
}
