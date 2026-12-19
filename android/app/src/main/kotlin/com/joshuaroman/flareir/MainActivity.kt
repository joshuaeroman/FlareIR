package com.joshuaroman.flareir

import android.Manifest
import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.location.Location
import android.location.LocationManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.ExifInterface
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.util.Log
import android.view.Display
import android.view.Surface
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.FileWriter
import java.io.PrintWriter
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.CRC32
import kotlin.math.abs
import kotlin.math.roundToLong

class MainActivity : FlutterActivity() {
    companion object {
        private const val TAG = "FlareIrHost"
        private const val VID = 0x09CB
        private const val PID = 0x1996
        private const val ACTION_USB_PERMISSION = "com.joshuaroman.flareir.USB_PERMISSION"
        private const val CH_METHOD = "com.joshuaroman.flareir/control"
        private const val CH_EVENTS = "com.joshuaroman.flareir/frames"
        private const val REQ_AUDIO = 2001
        private const val REQ_LOCATION = 2002
        private const val MAX_LOC_AGE_MS = 30L * 60L * 1000L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private lateinit var usbManager: UsbManager
    private lateinit var displayManager: DisplayManager

    private val running = AtomicBoolean(false)
    private val pendingDiag = AtomicBoolean(false)
    private val frameSeq = AtomicLong(0)
    private var conn: UsbDeviceConnection? = null
    private var claimed: List<UsbInterface> = emptyList()
    private var frameThread: Thread? = null
    private var iapThread: Thread? = null
    private var fileIoThread: Thread? = null

    private var serialBoard = ""
    private var serialLepton = ""
    private var fwOp = ""
    private var fwLep = ""
    private var autoShutter = true
    private var batPct = -1
    private var batV = Double.NaN
    private var chgState = ""
    private var chgMa = 0
    private var lastSledJson = ""

    // Video recorder state
    private var pendingVideoArgs: Map<String, Any?>? = null
    private var pendingVideoResult: MethodChannel.Result? = null
    private var pendingLocationResult: MethodChannel.Result? = null
    @Volatile private var cachedLocation: Location? = null
    private val muxerLock = Object()
    private val vidRecording = AtomicBoolean(false)
    private val vidEosSent = AtomicBoolean(false)
    private var videoCodec: MediaCodec? = null
    private var videoSurface: Surface? = null
    private var audioCodec: MediaCodec? = null
    private var audioRecord: AudioRecord? = null
    private var muxer: MediaMuxer? = null
    private var pfd: ParcelFileDescriptor? = null
    private var vidUri: Uri? = null
    private var vidName: String? = null
    private var vidW = 0
    private var vidH = 0
    private var audioEnabled = false
    private var audioRate = 48000
    private var vidTrack = -1
    private var audTrack = -1
    private var muxerStarted = false
    private var vidStartNs = 0L
    private var vidDrainThread: Thread? = null
    private var audThread: Thread? = null
    private var frameBmp: Bitmap? = null

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) = emitDisplayRotation()
    }

    private val usbReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val device: UsbDevice? = if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
            }
            when (intent.action) {
                ACTION_USB_PERMISSION -> {
                    if (intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false) && device != null) {
                        startDevice(device)
                    } else {
                        emit(mapOf("kind" to "status", "text" to "USB permission denied"))
                    }
                }
                UsbManager.ACTION_USB_DEVICE_ATTACHED -> {
                    if (device != null && isSupportedCamera(device)) requestOrStart(device)
                }
                UsbManager.ACTION_USB_DEVICE_DETACHED -> {
                    if (device != null && isSupportedCamera(device)) {
                        stopVideoInternal()
                        stopUsb()
                        emit(mapOf("kind" to "live", "value" to false))
                        emit(mapOf("kind" to "status", "text" to "Thermal camera disconnected"))
                    }
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        usbManager = getSystemService(Context.USB_SERVICE) as UsbManager
        displayManager = getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        displayManager.registerDisplayListener(displayListener, mainHandler)

        val filter = IntentFilter().apply {
            addAction(ACTION_USB_PERMISSION)
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(usbReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(usbReceiver, filter)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CH_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    emitDisplayRotation()
                }
                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CH_METHOD)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startUsb" -> {
                        checkAndStartUsb()
                        result.success(true)
                    }
                    "stopUsb" -> {
                        stopUsb()
                        result.success(true)
                    }
                    "dumpDiagnostics" -> {
                        pendingDiag.set(true)
                        result.success(true)
                    }
                    "saveJpegGallery" -> {
                        val name = call.argument<String>("name") ?: "FlareIR.jpg"
                        val bytes = call.argument<ByteArray>("bytes")
                        val wantLoc = call.argument<Boolean>("includeLocation") ?: false
                        val loc = if (wantLoc) getBestLocation() else null
                        result.success(bytes != null && saveJpegToGallery(name, bytes, loc))
                    }
                    "requestLocationPermission" -> {
                        if (hasLocationPermission()) {
                            refreshLocationIfAllowed()
                            result.success(true)
                        } else {
                            pendingLocationResult?.success(false)
                            pendingLocationResult = result
                            requestPermissions(
                                arrayOf(
                                    Manifest.permission.ACCESS_FINE_LOCATION,
                                    Manifest.permission.ACCESS_COARSE_LOCATION,
                                ),
                                REQ_LOCATION,
                            )
                        }
                    }
                    "refreshLocation" -> {
                        refreshLocationIfAllowed()
                        result.success(hasLocationPermission())
                    }
                    "startVideo" -> {
                        val name = call.argument<String>("name") ?: "FlareIR.mp4"
                        val w = call.argument<Int>("width") ?: 1280
                        val h = call.argument<Int>("height") ?: 960
                        val wantAudio = call.argument<Boolean>("audio") ?: false
                        val wantLoc = call.argument<Boolean>("includeLocation") ?: false
                        if (wantAudio && checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                            pendingVideoArgs = mapOf(
                                "name" to name,
                                "width" to w,
                                "height" to h,
                                "includeLocation" to wantLoc,
                            )
                            pendingVideoResult = result
                            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_AUDIO)
                        } else {
                            val loc = if (wantLoc) getBestLocation() else null
                            result.success(startVideoInternal(name, w, h, wantAudio, loc))
                        }
                    }
                    "pushVideoFrame" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        val w = call.argument<Int>("width") ?: vidW
                        val h = call.argument<Int>("height") ?: vidH
                        if (bytes != null) pushVideoRgba(bytes, w, h)
                        result.success(true)
                    }
                    "stopVideo" -> {
                        result.success(stopVideoInternal())
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_AUDIO) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            val args = pendingVideoArgs
            val res = pendingVideoResult
            pendingVideoArgs = null
            pendingVideoResult = null
            if (args != null && res != null) {
                val wantLoc = args["includeLocation"] as? Boolean ?: false
                val loc = if (wantLoc) getBestLocation() else null
                res.success(startVideoInternal(
                    args["name"] as String,
                    args["width"] as Int,
                    args["height"] as Int,
                    granted,
                    loc,
                ))
            }
        } else if (requestCode == REQ_LOCATION) {
            val granted = hasLocationPermission()
            if (granted) refreshLocationIfAllowed()
            val res = pendingLocationResult
            pendingLocationResult = null
            res?.success(granted)
        }
    }

    override fun onResume() {
        super.onResume()
        refreshLocationIfAllowed()
    }

    override fun onStop() {
        super.onStop()
        stopVideoInternal()
    }

    override fun onDestroy() {
        super.onDestroy()
        stopVideoInternal()
        displayManager.unregisterDisplayListener(displayListener)
        try { unregisterReceiver(usbReceiver) } catch (_: Exception) {}
        stopUsb()
    }

    private fun emit(map: Map<String, Any?>) {
        mainHandler.post { eventSink?.success(map) }
    }

    private fun emitDisplayRotation() {
        val d: Display? = if (Build.VERSION.SDK_INT >= 30) display else {
            @Suppress("DEPRECATION") windowManager.defaultDisplay
        }
        val deg = when (d?.rotation) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        emit(mapOf("kind" to "rotation", "deg" to deg))
    }

    private fun isSupportedCamera(d: UsbDevice) = d.vendorId == VID && d.productId == PID

    private fun checkAndStartUsb() {
        if (running.get()) return
        val dev = usbManager.deviceList.values.firstOrNull { isSupportedCamera(it) }
        if (dev == null) {
            emit(mapOf("kind" to "live", "value" to false))
            emit(mapOf("kind" to "status", "text" to "Waiting for thermal camera USB…"))
            return
        }
        requestOrStart(dev)
    }

    private fun requestOrStart(device: UsbDevice) {
        if (usbManager.hasPermission(device)) {
            startDevice(device)
        } else {
            val piIntent = Intent(ACTION_USB_PERMISSION).apply { setPackage(packageName) }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            val pi = PendingIntent.getBroadcast(this, 0, piIntent, flags)
            emit(mapOf("kind" to "status", "text" to "Requesting USB permission…"))
            usbManager.requestPermission(device, pi)
        }
    }

    @Synchronized
    private fun startDevice(device: UsbDevice) {
        if (running.get()) return
        val c = usbManager.openDevice(device) ?: run {
            emit(mapOf("kind" to "status", "text" to "Failed to open USB device"))
            return
        }
        val ifaces = mutableListOf<UsbInterface>()
        var epIap: UsbEndpoint? = null
        var epFileIo: UsbEndpoint? = null
        var epFrame: UsbEndpoint? = null
        for (i in 0 until device.interfaceCount) {
            val intf = device.getInterface(i)
            if (c.claimInterface(intf, true)) ifaces.add(intf)
            for (e in 0 until intf.endpointCount) {
                val ep = intf.getEndpoint(e)
                if (ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK && ep.direction == UsbConstants.USB_DIR_IN) {
                    when (ep.address) {
                        0x81 -> epIap = ep
                        0x83 -> epFileIo = ep
                        0x85 -> epFrame = ep
                    }
                }
            }
        }
        if (epFrame == null) {
            ifaces.forEach { c.releaseInterface(it) }
            c.close()
            emit(mapOf("kind" to "status", "text" to "Frame endpoint 0x85 not found"))
            return
        }
        conn = c
        claimed = ifaces
        setAlt(c, 2, 0); setAlt(c, 1, 0)
        Thread.sleep(100)
        setAlt(c, 1, 1); setAlt(c, 2, 1)

        running.set(true)
        emit(mapOf("kind" to "live", "value" to true))
        emit(mapOf("kind" to "status", "text" to "Streaming from thermal camera"))

        epIap?.let { ep ->
            iapThread = Thread({ iapLoop(c, ep) }, "flareir-iap").apply { isDaemon = true; start() }
        }
        epFileIo?.let { ep ->
            fileIoThread = Thread({
                val b = ByteArray(4096)
                while (running.get()) c.bulkTransfer(ep, b, b.size, 500)
            }, "flareir-fileio").apply { isDaemon = true; start() }
        }
        frameThread = Thread({ frameLoop(c, epFrame) }, "flareir-frame").apply { isDaemon = true; start() }
    }

    @Synchronized
    private fun stopUsb() {
        running.set(false)
        frameThread?.interrupt(); frameThread = null
        iapThread?.interrupt(); iapThread = null
        fileIoThread?.interrupt(); fileIoThread = null
        conn?.let { c ->
            try { setAlt(c, 2, 0); setAlt(c, 1, 0) } catch (_: Exception) {}
            claimed.forEach { try { c.releaseInterface(it) } catch (_: Exception) {} }
            try { c.close() } catch (_: Exception) {}
        }
        conn = null
        claimed = emptyList()
    }

    private fun setAlt(c: UsbDeviceConnection, iface: Int, alt: Int) =
        c.controlTransfer(0x01, 0x0B, alt, iface, null, 0, 1000)

    private fun iapLoop(c: UsbDeviceConnection, ep: UsbEndpoint) {
        val tmp = ByteArray(4096)
        val buf = ByteArray(65536)
        var len = 0
        while (running.get()) {
            val n = c.bulkTransfer(ep, tmp, tmp.size, 500)
            if (n <= 0) continue
            if (len + n > buf.size) len = 0
            System.arraycopy(tmp, 0, buf, len, n)
            len += n
            while (len >= 16) {
                val idx = findMagic(buf, len, 0xCC, 0x01, 0x00, 0x00)
                if (idx < 0) {
                    if (len > 3) { System.arraycopy(buf, len - 3, buf, 0, 3); len = 3 }
                    break
                }
                if (idx > 0) { System.arraycopy(buf, idx, buf, 0, len - idx); len -= idx }
                if (len < 16) break
                val plen = u32le(buf, 8)
                val expCrc = u32le(buf, 12).toLong() and 0xFFFFFFFFL
                val crc = CRC32().apply { update(buf, 0, 12) }.value
                if (plen < 0 || plen > 32768 || crc != expCrc) {
                    System.arraycopy(buf, 4, buf, 0, len - 4); len -= 4; continue
                }
                val tot = 16 + plen
                if (len < tot) break
                var end = tot
                while (end > 16 && buf[end - 1].toInt() == 0) end--
                val str = String(buf, 16, end - 16, StandardCharsets.UTF_8)
                handleIapJson(str)
                val rem = len - tot
                if (rem > 0) System.arraycopy(buf, tot, buf, 0, rem)
                len = rem
            }
        }
    }

    private fun handleIapJson(json: String) {
        if (!json.startsWith("{")) return
        try {
            val obj = JSONObject(json)
            val data = obj.optJSONObject("data") ?: return
            when (obj.optString("type")) {
                "sledInformation" -> {
                    lastSledJson = json
                    serialBoard = data.optString("serialNumberBoard", serialBoard)
                    serialLepton = data.optString("serialNumberLepton", serialLepton)
                    fwOp = data.optString("versionRosebudOperationalESW", fwOp)
                    fwLep = data.optString("versionLepton", fwLep)
                    autoShutter = data.optString("automaticShutter", "Y").equals("Y", ignoreCase = true)
                }
                "batteryVoltageUpdate" -> {
                    batPct = data.optInt("percentage", batPct)
                    batV = data.optDouble("voltage", batV)
                }
                "batteryChargingStateUpdate" -> chgState = data.optString("chargingState", chgState)
                "batteryChargingCurrentUpdate" -> chgMa = data.optInt("chargingCurrent", chgMa)
                else -> return
            }
            emit(mapOf(
                "kind" to "info",
                "serialBoard" to serialBoard,
                "serialLepton" to serialLepton,
                "fwOp" to fwOp,
                "fwLep" to fwLep,
                "autoShutter" to autoShutter,
                "batPct" to batPct,
                "batV" to batV,
                "chgState" to chgState,
                "chgMa" to chgMa,
            ))
        } catch (_: Exception) {}
    }

    private fun frameLoop(c: UsbDeviceConnection, ep: UsbEndpoint) {
        val chunk = ByteArray(16384)
        val buf = ByteArray(512 * 1024)
        var len = 0
        while (running.get()) {
            val n = c.bulkTransfer(ep, chunk, chunk.size, 1000)
            if (n <= 0) continue
            if (len + n > buf.size) len = 0
            System.arraycopy(chunk, 0, buf, len, n)
            len += n
            while (running.get()) {
                val idx = findMagic(buf, len, 0xEF, 0xBE, 0x00, 0x00)
                if (idx < 0) {
                    if (len > 3) { System.arraycopy(buf, len - 3, buf, 0, 3); len = 3 }
                    break
                }
                if (idx > 0) { System.arraycopy(buf, idx, buf, 0, len - idx); len -= idx }
                if (len < 28) break
                val fs = u32le(buf, 8)
                val ts = u32le(buf, 12)
                val js = u32le(buf, 16)
                val ss = u32le(buf, 20)
                if (fs <= 0 || fs > 400_000 || ts < 0 || js < 0 || ss < 0 || ts.toLong() + js + ss > fs + 64) {
                    System.arraycopy(buf, 4, buf, 0, len - 4); len -= 4; continue
                }
                val tot = 28 + fs
                if (len < tot) break
                val thermal = buf.copyOfRange(28, 28 + ts)
                val visible = if (js > 0) buf.copyOfRange(28 + ts, 28 + ts + js) else null
                var sEnd = 28 + ts + js + ss
                while (sEnd > 28 + ts + js && buf[sEnd - 1].toInt() == 0) sEnd--
                val statusJson = if (ss > 0) String(buf, 28 + ts + js, sEnd - (28 + ts + js), StandardCharsets.UTF_8) else ""
                var ffc = "FFC_VALID_RAD"
                var shutterK: Double? = null
                try {
                    val st = JSONObject(statusJson)
                    ffc = st.optString("ffcState", ffc)
                    if (st.has("shutterTemperature")) shutterK = st.optDouble("shutterTemperature")
                } catch (_: Exception) {}

                if (pendingDiag.compareAndSet(true, false)) {
                    writeDiag(thermal, visible, statusJson)
                }

                emit(mapOf(
                    "kind" to "frame",
                    "seq" to frameSeq.incrementAndGet(),
                    "thermal" to thermal,
                    "visible" to visible,
                    "statusJson" to statusJson,
                    "ffcState" to ffc,
                    "shutterK" to shutterK,
                ))

                val rem = len - tot
                if (rem > 0) System.arraycopy(buf, tot, buf, 0, rem)
                len = rem
            }
        }
    }

    private fun writeDiag(thermal: ByteArray, visible: ByteArray?, statusJson: String) {
        val dir = getExternalFilesDir(null) ?: return
        try {
            dir.mkdirs()
            PrintWriter(FileWriter(File(dir, "diag.txt"), false)).use { pw ->
                pw.println("sledInfo=$lastSledJson")
                pw.println("battery=$batPct% ${batV}V $chgState ${chgMa}mA")
                pw.println("status=$statusJson")
            }
            FileOutputStream(File(dir, "diag_thermal.bin")).use { it.write(thermal) }
            if (visible != null) FileOutputStream(File(dir, "diag_visible.jpg")).use { it.write(visible) }
            emit(mapOf("kind" to "status", "text" to "Diagnostics saved to diag.txt"))
        } catch (_: Exception) {}
    }

    private fun hasLocationPermission(): Boolean =
        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    private fun getBestLastKnownLocation(): Location? {
        if (!hasLocationPermission()) return null
        return try {
            val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
            val providers = linkedSetOf<String>()
            if (Build.VERSION.SDK_INT >= 31) providers.add(LocationManager.FUSED_PROVIDER)
            providers.add(LocationManager.GPS_PROVIDER)
            providers.add(LocationManager.NETWORK_PROVIDER)
            providers.add(LocationManager.PASSIVE_PROVIDER)
            providers.addAll(lm.getProviders(true))

            val now = System.currentTimeMillis()
            var best: Location? = null
            for (provider in providers) {
                val loc = try { lm.getLastKnownLocation(provider) } catch (_: Exception) { null } ?: continue
                if (now - loc.time > MAX_LOC_AGE_MS) continue
                val curBest = best
                if (curBest == null) {
                    best = loc
                } else {
                    val ageDiff = loc.time - curBest.time
                    if (ageDiff > 120_000L || (abs(ageDiff) <= 120_000L && loc.accuracy < curBest.accuracy)) {
                        best = loc
                    }
                }
            }
            best
        } catch (_: Exception) {
            null
        }
    }

    private fun getBestLocation(): Location? {
        val last = getBestLastKnownLocation()
        val cached = cachedLocation
        val now = System.currentTimeMillis()
        if (cached != null && now - cached.time <= MAX_LOC_AGE_MS) {
            if (last == null || cached.time >= last.time - 60_000L) return cached
        }
        return last
    }

    @SuppressLint("MissingPermission")
    private fun refreshLocationIfAllowed() {
        if (!hasLocationPermission() || Build.VERSION.SDK_INT < 30) return
        try {
            val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
            val provider = when {
                Build.VERSION.SDK_INT >= 31 && lm.allProviders.contains(LocationManager.FUSED_PROVIDER) ->
                    LocationManager.FUSED_PROVIDER
                lm.isProviderEnabled(LocationManager.GPS_PROVIDER) -> LocationManager.GPS_PROVIDER
                lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) -> LocationManager.NETWORK_PROVIDER
                else -> return
            }
            lm.getCurrentLocation(provider, null, mainExecutor) { loc ->
                if (loc != null) cachedLocation = loc
            }
        } catch (_: Exception) {}
    }

    private fun toExifDms(coord: Double): String {
        var totalSec10k = (abs(coord) * 3600.0 * 10000.0).roundToLong()
        val deg = totalSec10k / (3600L * 10000L)
        totalSec10k -= deg * 3600L * 10000L
        val min = totalSec10k / (60L * 10000L)
        totalSec10k -= min * 60L * 10000L
        return "$deg/1,$min/1,$totalSec10k/10000"
    }

    private fun formatExifOffset(nowMs: Long): String {
        val offMin = TimeZone.getDefault().getOffset(nowMs) / 60_000
        val sign = if (offMin >= 0) "+" else "-"
        val absMin = abs(offMin)
        return "%s%02d:%02d".format(Locale.US, sign, absMin / 60, absMin % 60)
    }

    private fun writeJpegExif(uri: Uri, nowMs: Long, loc: Location?) {
        if (Build.VERSION.SDK_INT < 24) return
        try {
            contentResolver.openFileDescriptor(uri, "rw")?.use { fd ->
                val exif = ExifInterface(fd.fileDescriptor)
                val localFmt = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US)
                val dt = localFmt.format(Date(nowMs))
                val offset = formatExifOffset(nowMs)
                val subSec = "%03d".format(Locale.US, nowMs % 1000L)

                exif.setAttribute(ExifInterface.TAG_DATETIME, dt)
                exif.setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, dt)
                exif.setAttribute(ExifInterface.TAG_DATETIME_DIGITIZED, dt)
                exif.setAttribute(ExifInterface.TAG_SUBSEC_TIME_ORIGINAL, subSec)
                exif.setAttribute("OffsetTime", offset)
                exif.setAttribute("OffsetTimeOriginal", offset)
                exif.setAttribute("OffsetTimeDigitized", offset)
                exif.setAttribute(ExifInterface.TAG_MAKE, "FlareIR")
                exif.setAttribute(ExifInterface.TAG_SOFTWARE, "FlareIR")

                if (loc != null) {
                    exif.setAttribute(ExifInterface.TAG_GPS_LATITUDE_REF, if (loc.latitude >= 0) "N" else "S")
                    exif.setAttribute(ExifInterface.TAG_GPS_LATITUDE, toExifDms(loc.latitude))
                    exif.setAttribute(ExifInterface.TAG_GPS_LONGITUDE_REF, if (loc.longitude >= 0) "E" else "W")
                    exif.setAttribute(ExifInterface.TAG_GPS_LONGITUDE, toExifDms(loc.longitude))
                    if (loc.hasAltitude()) {
                        val altMm = (abs(loc.altitude) * 1000.0).roundToLong()
                        exif.setAttribute(ExifInterface.TAG_GPS_ALTITUDE, "$altMm/1000")
                        exif.setAttribute(ExifInterface.TAG_GPS_ALTITUDE_REF, if (loc.altitude >= 0) "0" else "1")
                    }
                    val utcDate = SimpleDateFormat("yyyy:MM:dd", Locale.US).apply {
                        timeZone = TimeZone.getTimeZone("UTC")
                    }.format(Date(loc.time))
                    val utcTime = SimpleDateFormat("HH/1,mm/1,ss/1", Locale.US).apply {
                        timeZone = TimeZone.getTimeZone("UTC")
                    }.format(Date(loc.time))
                    exif.setAttribute(ExifInterface.TAG_GPS_DATESTAMP, utcDate)
                    exif.setAttribute(ExifInterface.TAG_GPS_TIMESTAMP, utcTime)
                }
                exif.saveAttributes()
            }
        } catch (e: Exception) {
            Log.w(TAG, "EXIF metadata write failed", e)
        }
    }

    private fun saveJpegToGallery(name: String, bytes: ByteArray, loc: Location?): Boolean {
        val nowMs = System.currentTimeMillis()
        val nowSec = nowMs / 1000L
        val cv = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            put(MediaStore.Images.Media.DATE_TAKEN, nowMs)
            put(MediaStore.Images.Media.DATE_ADDED, nowSec)
            put(MediaStore.Images.Media.DATE_MODIFIED, nowSec)
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_DCIM + "/FlareIR")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
        }
        val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, cv) ?: return false
        return try {
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) } ?: return false
            writeJpegExif(uri, nowMs, loc)
            if (Build.VERSION.SDK_INT >= 29) {
                contentResolver.update(uri, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null)
            }
            true
        } catch (_: Exception) {
            contentResolver.delete(uri, null, null)
            false
        }
    }

    // --- Hardware H.264 MP4 + AAC-LC Mic Video Recording ---

    @Synchronized
    private fun startVideoInternal(
        name: String,
        w: Int,
        h: Int,
        wantAudio: Boolean,
        loc: Location?,
    ): Map<String, Any> {
        if (vidRecording.get()) return mapOf("ok" to true, "audio" to audioEnabled)
        vidW = w; vidH = h; vidName = name
        val nowMs = System.currentTimeMillis()
        val nowSec = nowMs / 1000L
        val cv = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, name)
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.DATE_TAKEN, nowMs)
            put(MediaStore.Video.Media.DATE_ADDED, nowSec)
            put(MediaStore.Video.Media.DATE_MODIFIED, nowSec)
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_DCIM + "/FlareIR")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
        }
        return try {
            vidUri = contentResolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, cv)
                ?: error("MediaStore insert null")
            pfd = contentResolver.openFileDescriptor(vidUri!!, "rw") ?: error("pfd null")
            muxer = MediaMuxer(pfd!!.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4).apply {
                if (loc != null) {
                    setLocation(loc.latitude.toFloat(), loc.longitude.toFloat())
                }
            }

            val vFmt = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, 6_000_000)
                setInteger(MediaFormat.KEY_FRAME_RATE, 10)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
            }
            videoCodec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC).apply {
                configure(vFmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                videoSurface = createInputSurface()
                start()
            }
            audioEnabled = if (wantAudio) initAudio() else false
            vidTrack = -1; audTrack = -1; muxerStarted = false
            vidEosSent.set(false)
            vidStartNs = System.nanoTime()
            vidRecording.set(true)

            vidDrainThread = Thread({ drainVideo() }, "flareir-vid-mux").apply { isDaemon = true; start() }
            if (audioEnabled) {
                audioRecord?.startRecording()
                audThread = Thread({ audioLoop() }, "flareir-aud-mux").apply { isDaemon = true; start() }
            }
            mapOf("ok" to true, "audio" to audioEnabled)
        } catch (e: Exception) {
            Log.e(TAG, "startVideo failed", e)
            cleanupVideo()
            vidUri?.let { contentResolver.delete(it, null, null) }; vidUri = null
            mapOf("ok" to false, "audio" to false)
        }
    }

    @SuppressLint("MissingPermission")
    private fun initAudio(): Boolean {
        for (rate in intArrayOf(48000, 44100)) {
            try {
                val minB = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
                if (minB <= 0) continue
                val ar = AudioRecord(MediaRecorder.AudioSource.MIC, rate, AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT, maxOf(minB * 2, rate / 5))
                if (ar.state != AudioRecord.STATE_INITIALIZED) { ar.release(); continue }
                val aFmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, rate, 1).apply {
                    setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                    setInteger(MediaFormat.KEY_BIT_RATE, 96_000)
                    setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
                }
                val ac = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC).apply {
                    configure(aFmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                    start()
                }
                audioRecord = ar; audioCodec = ac; audioRate = rate
                return true
            } catch (_: Exception) {}
        }
        return false
    }

    private fun pushVideoRgba(rgba: ByteArray, w: Int, h: Int) {
        if (!vidRecording.get() || videoSurface == null || vidEosSent.get()) return
        try {
            var bmp = frameBmp
            if (bmp == null || bmp.width != w || bmp.height != h) {
                bmp?.recycle()
                bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                frameBmp = bmp
            }
            bmp.copyPixelsFromBuffer(ByteBuffer.wrap(rgba))
            val canvas = videoSurface!!.lockCanvas(null) ?: return
            try {
                canvas.drawBitmap(bmp, null, Rect(0, 0, canvas.width, canvas.height), null)
            } finally {
                videoSurface!!.unlockCanvasAndPost(canvas)
            }
        } catch (_: Exception) {}
    }

    @Synchronized
    private fun stopVideoInternal(): String? {
        if (!vidRecording.compareAndSet(true, false)) return null
        val finished = vidName
        if (vidEosSent.compareAndSet(false, true)) {
            try { videoCodec?.signalEndOfInputStream() } catch (_: Exception) {}
        }
        audThread?.join(3000); audThread = null
        vidDrainThread?.join(4000); vidDrainThread = null
        val hadData: Boolean
        synchronized(muxerLock) {
            hadData = muxerStarted
            cleanupVideo()
        }
        vidUri?.let { uri ->
            if (hadData) {
                if (Build.VERSION.SDK_INT >= 29) {
                    contentResolver.update(uri, ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }, null, null)
                }
            } else {
                contentResolver.delete(uri, null, null)
            }
        }
        vidUri = null; vidName = null
        return if (hadData) finished else null
    }

    private fun drainVideo() {
        val info = MediaCodec.BufferInfo()
        var lastPts = -1L
        var tries = 0
        while (true) {
            val vc = videoCodec ?: break
            val idx = try { vc.dequeueOutputBuffer(info, 20_000) } catch (_: Exception) { break }
            if (idx == MediaCodec.INFO_TRY_AGAIN_LATER) {
                if (!vidRecording.get() && vidEosSent.get() && ++tries > 50) break
                continue
            }
            tries = 0
            if (idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                synchronized(muxerLock) {
                    if (vidTrack < 0 && muxer != null) {
                        vidTrack = muxer!!.addTrack(vc.outputFormat)
                        tryStartMuxer()
                    }
                }
            } else if (idx >= 0) {
                val buf = vc.getOutputBuffer(idx)
                val cfg = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                if (buf != null && info.size > 0 && !cfg) {
                    synchronized(muxerLock) {
                        if (!muxerStarted) waitMuxer(1500)
                        if (muxerStarted && vidTrack >= 0) {
                            var pts = maxOf(0L, (System.nanoTime() - vidStartNs) / 1000L)
                            if (pts <= lastPts) pts = lastPts + 1000L
                            lastPts = pts
                            info.presentationTimeUs = pts
                            buf.position(info.offset); buf.limit(info.offset + info.size)
                            muxer!!.writeSampleData(vidTrack, buf, info)
                        }
                    }
                }
                vc.releaseOutputBuffer(idx, false)
                if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) break
            }
        }
    }

    private fun audioLoop() {
        val pcm = ByteArray(4096)
        val info = MediaCodec.BufferInfo()
        var fed = 0L
        var lastPts = -1L
        var eosQueued = false
        var eosOut = false
        while (!eosOut) {
            val ac = audioCodec ?: break
            val ar = audioRecord ?: break
            if (!eosQueued) {
                val inIdx = try { ac.dequeueInputBuffer(10_000) } catch (_: Exception) { break }
                if (inIdx >= 0) {
                    if (!vidRecording.get()) {
                        ac.queueInputBuffer(inIdx, 0, 0, (fed * 1_000_000L) / audioRate, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        eosQueued = true
                    } else {
                        val ib = ac.getInputBuffer(inIdx)
                        if (ib != null) {
                            val r = ar.read(pcm, 0, minOf(pcm.size, ib.capacity()))
                            val pts = (fed * 1_000_000L) / audioRate
                            if (r > 0) {
                                ib.clear(); ib.put(pcm, 0, r); fed += r / 2
                                ac.queueInputBuffer(inIdx, 0, r, pts, 0)
                            } else {
                                ac.queueInputBuffer(inIdx, 0, 0, pts, 0)
                            }
                        }
                    }
                }
            }
            while (true) {
                val oi = try { ac.dequeueOutputBuffer(info, if (eosQueued) 15_000 else 0) } catch (_: Exception) { eosOut = true; break }
                if (oi == MediaCodec.INFO_TRY_AGAIN_LATER) break
                if (oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    synchronized(muxerLock) {
                        if (audTrack < 0 && muxer != null) {
                            audTrack = muxer!!.addTrack(ac.outputFormat)
                            tryStartMuxer()
                        }
                    }
                } else if (oi >= 0) {
                    val ob = ac.getOutputBuffer(oi)
                    val cfg = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                    if (ob != null && info.size > 0 && !cfg) {
                        synchronized(muxerLock) {
                            if (!muxerStarted) waitMuxer(1500)
                            if (muxerStarted && audTrack >= 0) {
                                if (info.presentationTimeUs <= lastPts) info.presentationTimeUs = lastPts + 100L
                                lastPts = info.presentationTimeUs
                                ob.position(info.offset); ob.limit(info.offset + info.size)
                                muxer!!.writeSampleData(audTrack, ob, info)
                            }
                        }
                    }
                    ac.releaseOutputBuffer(oi, false)
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) { eosOut = true; break }
                }
            }
        }
    }

    private fun tryStartMuxer() {
        if (muxerStarted || muxer == null) return
        if (vidTrack >= 0 && (!audioEnabled || audTrack >= 0)) {
            muxer!!.start(); muxerStarted = true; muxerLock.notifyAll()
        }
    }

    private fun waitMuxer(ms: Long) {
        val end = System.currentTimeMillis() + ms
        while (!muxerStarted && System.currentTimeMillis() < end) {
            try { muxerLock.wait(50) } catch (_: InterruptedException) { break }
        }
    }

    private fun cleanupVideo() {
        try { audioRecord?.stop() } catch (_: Exception) {}
        try { audioRecord?.release() } catch (_: Exception) {}; audioRecord = null
        try { audioCodec?.stop() } catch (_: Exception) {}
        try { audioCodec?.release() } catch (_: Exception) {}; audioCodec = null
        try { videoCodec?.stop() } catch (_: Exception) {}
        try { videoCodec?.release() } catch (_: Exception) {}; videoCodec = null
        try { videoSurface?.release() } catch (_: Exception) {}; videoSurface = null
        if (muxerStarted) try { muxer?.stop() } catch (_: Exception) {}
        try { muxer?.release() } catch (_: Exception) {}; muxer = null
        try { pfd?.close() } catch (_: Exception) {}; pfd = null
        frameBmp?.recycle(); frameBmp = null
        muxerStarted = false; vidTrack = -1; audTrack = -1
    }

    private fun findMagic(buf: ByteArray, len: Int, m0: Int, m1: Int, m2: Int, m3: Int): Int {
        for (i in 0..(len - 4)) {
            if ((buf[i].toInt() and 0xFF) == m0 &&
                (buf[i + 1].toInt() and 0xFF) == m1 &&
                (buf[i + 2].toInt() and 0xFF) == m2 &&
                (buf[i + 3].toInt() and 0xFF) == m3
            ) return i
        }
        return -1
    }

    private fun u32le(buf: ByteArray, off: Int): Int =
        (buf[off].toInt() and 0xFF) or
            ((buf[off + 1].toInt() and 0xFF) shl 8) or
            ((buf[off + 2].toInt() and 0xFF) shl 16) or
            ((buf[off + 3].toInt() and 0xFF) shl 24)
}
