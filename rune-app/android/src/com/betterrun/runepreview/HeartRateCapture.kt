package com.betterrun.runepreview

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.ParcelUuid
import android.util.Base64
import com.betterrun.runepreview.recorder.Mark
import java.util.UUID

internal data class Belt(val address: String, val name: String) {
    private val stableId get() = UUID.nameUUIDFromBytes("BetterRun Android $address".toByteArray()).toString()
    fun describe() = json("id" to address, "name" to name)
    fun source() = json("id" to "bluetooth:$stableId", "name" to name, "device" to stableId)
}

internal fun heartRate(packet: ByteArray): Int? {
    val flags = packet.firstOrNull()?.toInt()?.and(0xff) ?: return null
    val wide = flags and 1 != 0
    var offset = if (wide) 3 else 2
    if (packet.size < offset || flags and 0x06 == 0x04) return null
    val bpm = (packet[1].toInt() and 0xff) + if (wide) (packet[2].toInt() and 0xff) * 256 else 0
    if (flags and 0x08 != 0) offset += 2
    if (flags and 0x10 != 0) {
        if (packet.size <= offset || (packet.size - offset) % 2 != 0) return null
    } else if (offset != packet.size) return null
    return bpm.takeIf { it > 0 }
}

/** Android BLE callbacks, reconnects, and recorder actions run on the same worker. */
@SuppressLint("MissingPermission") // The controller gates discovery and connection on runtime grants.
internal class HeartRateCapture(
    private val context: Context,
    private val worker: Handler,
    private val changed: () -> Unit,
    private val observation: (Belt, ByteArray, Mark) -> Unit,
) {
    private val references = context.getSharedPreferences("sensors", Context.MODE_PRIVATE)
    private val manager: BluetoothManager? = context.getSystemService(BluetoothManager::class.java)
    private var scanner: BluetoothLeScanner? = null
    private var gatt: BluetoothGatt? = null
    private var enabled = false
    private var reconnectPending = false
    private val candidates = linkedMapOf<String, Belt>()
    var issue: String? = null
        private set
    var chosen: Belt? = references.getString("belt.address", null)?.let {
        Belt(it, references.getString("belt.name", null) ?: "Heart-rate belt")
    }
        private set
    var lastReading: Pair<Int, Mark>? = null
        private set
    val browsing get() = scanner != null
    val found get() = candidates.values.toList()
    val ready get() = lastReading?.let { Mark.now().uptime - it.second.uptime in 0.0..10.0 } ?: false

    fun setEnabled(value: Boolean) {
        enabled = value
        if (value) connect() else {
            stopScan()
            closeConnection()
        }
    }

    fun scan() {
        stopScan()
        candidates.clear()
        try {
            val current = manager?.adapter?.bluetoothLeScanner ?: error("Turn on Bluetooth to find a belt.")
            val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid(HEART_RATE_SERVICE)).build()
            val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
            current.startScan(listOf(filter), settings, scanCallback)
            scanner = current
            issue = null
            worker.postDelayed(stopDiscovery, 12_000L)
        } catch (error: RuntimeException) {
            issue = error.message ?: "Bluetooth discovery is unavailable."
        }
        changed()
    }

    fun select(address: String) {
        val belt = candidates[address] ?: error("This belt is no longer in the discovery results.")
        stopScan()
        closeConnection()
        references.edit().putString("belt.address", belt.address).putString("belt.name", belt.name).apply()
        chosen = belt
        connect()
        changed()
    }

    fun forget() {
        stopScan()
        closeConnection()
        references.edit().remove("belt.address").remove("belt.name").apply()
        chosen = null
        issue = null
        changed()
    }

    private val stopDiscovery = Runnable { stopScan(); changed() }
    private val reconnect = Runnable { reconnectPending = false; connect() }
    private val connectionTimeout = Runnable {
        closeConnection()
        issue = "The heart-rate belt did not connect. Retrying…"
        scheduleReconnect()
        changed()
    }

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            worker.post {
                if (scanner == null) return@post
                val address = result.device.address
                val name = result.scanRecord?.deviceName ?: "Heart-rate belt"
                candidates[address] = Belt(address, name)
                changed()
            }
        }

        override fun onScanFailed(errorCode: Int) {
            worker.post {
                stopScan()
                issue = "Bluetooth discovery failed ($errorCode)."
                changed()
            }
        }
    }

    private fun stopScan() {
        worker.removeCallbacks(stopDiscovery)
        val current = scanner
        scanner = null
        if (current != null) runCatching { current.stopScan(scanCallback) }
    }

    private fun connect() {
        val belt = chosen ?: return
        if (!enabled || gatt != null || reconnectPending) return
        try {
            val device = manager?.adapter?.getRemoteDevice(belt.address) ?: error("Bluetooth is unavailable.")
            gatt = device.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE, BluetoothDevice.PHY_LE_1M_MASK, worker)
                ?: error("Could not connect to the heart-rate belt.")
            worker.postDelayed(connectionTimeout, 15_000L)
            issue = null
        } catch (error: RuntimeException) {
            issue = error.message ?: "Could not connect to the heart-rate belt."
            scheduleReconnect()
        }
        changed()
    }

    private fun closeConnection() {
        worker.removeCallbacks(reconnect)
        worker.removeCallbacks(connectionTimeout)
        reconnectPending = false
        val current = gatt
        gatt = null
        lastReading = null
        if (current != null) runCatching { current.close() }
    }

    private fun scheduleReconnect() {
        if (!enabled || chosen == null || reconnectPending) return
        reconnectPending = true
        worker.postDelayed(reconnect, 4000L)
    }

    private fun connectionFailed(connection: BluetoothGatt, message: String) {
        if (gatt !== connection) return
        closeConnection()
        issue = message
        scheduleReconnect()
        changed()
    }

    private val gattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(connection: BluetoothGatt, status: Int, newState: Int) {
            if (gatt !== connection) return
            if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED) {
                connectionFailed(connection, "Heart-rate belt disconnected. Reconnecting…")
            } else if (newState == BluetoothProfile.STATE_CONNECTED && !runCatching { connection.discoverServices() }.getOrDefault(false)) {
                connectionFailed(connection, "Could not discover the heart-rate service.")
            }
        }

        override fun onServicesDiscovered(connection: BluetoothGatt, status: Int) {
            if (gatt !== connection) return
            val characteristic = connection.getService(HEART_RATE_SERVICE)?.getCharacteristic(HEART_RATE_MEASUREMENT)
            val descriptor = characteristic?.getDescriptor(CLIENT_CONFIGURATION)
            if (status != BluetoothGatt.GATT_SUCCESS || characteristic == null || descriptor == null ||
                !runCatching { subscribe(connection, characteristic, descriptor) }.getOrDefault(false)) {
                connectionFailed(connection, "The belt did not expose standard heart-rate notifications.")
            }
        }

        override fun onDescriptorWrite(connection: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            if (gatt !== connection || descriptor.uuid != CLIENT_CONFIGURATION) return
            if (status != BluetoothGatt.GATT_SUCCESS) {
                connectionFailed(connection, "Could not subscribe to heart-rate notifications.")
            } else {
                worker.removeCallbacks(connectionTimeout)
                issue = null
                changed()
            }
        }

        override fun onCharacteristicChanged(connection: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            deliver(connection, characteristic, value)
        }

        @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
        override fun onCharacteristicChanged(connection: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            val value = characteristic.value ?: return
            deliver(connection, characteristic, value)
        }

        private fun deliver(connection: BluetoothGatt, characteristic: BluetoothGattCharacteristic, packet: ByteArray) {
            val belt = chosen ?: return
            if (gatt !== connection || characteristic.uuid != HEART_RATE_MEASUREMENT) return
            val received = Mark.now()
            lastReading = heartRate(packet)?.let { it to received }
            observation(belt, packet.copyOf(), received)
        }
    }

    @Suppress("DEPRECATION")
    private fun subscribe(connection: BluetoothGatt, characteristic: BluetoothGattCharacteristic, descriptor: BluetoothGattDescriptor): Boolean {
        if (!connection.setCharacteristicNotification(characteristic, true)) return false
        val notify = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        if (Build.VERSION.SDK_INT >= 33) return connection.writeDescriptor(descriptor, notify) == 0
        descriptor.value = notify
        return connection.writeDescriptor(descriptor)
    }

    companion object {
        private val HEART_RATE_SERVICE = UUID.fromString("0000180d-0000-1000-8000-00805f9b34fb")
        private val HEART_RATE_MEASUREMENT = UUID.fromString("00002a37-0000-1000-8000-00805f9b34fb")
        private val CLIENT_CONFIGURATION = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

        fun evidence(belt: Belt, value: ByteArray, received: Mark) = json(
            "id" to UUID.randomUUID().toString(),
            "delivered" to received.encode(),
            "source" to belt.source(),
            "evidence" to json("kind" to "bluetoothReceipt", "packet" to Base64.encodeToString(value, Base64.NO_WRAP)),
        )
    }
}
