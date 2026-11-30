package com.student.student_player

import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource
import java.security.spec.MGF1ParameterSpec

class MainActivity : FlutterActivity() {
    private val worker = Executors.newFixedThreadPool(2)
    private val ui = Handler(Looper.getMainLooper())
    private val sessions = ConcurrentHashMap<String, ByteArray>()

    companion object {
        private const val CHANNEL = "com.student.student_player/native"
        private const val KEY_ALIAS = "student-course-device-v1"
        private const val MAX_LICENSE_BYTES = 1024 * 1024
        private const val CHUNK_BYTES = 1024 * 1024
        private val ASSET_PATH = Regex("^assets/(video|slide-[0-9]{3})\\.enc$")
        private val FOLDER_NAME = Regex("^[a-z0-9][a-z0-9_-]{0,63}-[a-f0-9]{16}$")
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            worker.execute {
                try {
                    val value: Any? = when (call.method) {
                        "getRegistration" -> getRegistration()
                        "openSession" -> openSession(call)
                        "decryptChunk" -> decryptChunk(call)
                        "closeSession" -> closeSession(call)
                        "inspectBundle" -> inspectBundle(call)
                        "importBundle" -> importBundle(call)
                        "listBundles" -> listBundles()
                        else -> throw IllegalArgumentException("Unknown native operation")
                    }
                    ui.post { result.success(value) }
                } catch (error: Exception) {
                    ui.post { result.error("COURSE_ERROR", error.message ?: "Course operation failed", null) }
                }
            }
        }
    }

    override fun onDestroy() {
        sessions.values.forEach { it.fill(0) }
        sessions.clear()
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun text(call: MethodCall, key: String): String =
        call.argument<String>(key)?.takeIf { it.isNotEmpty() }
            ?: throw IllegalArgumentException("Missing $key")

    private fun bytes(call: MethodCall, key: String): ByteArray =
        call.argument<ByteArray>(key) ?: throw IllegalArgumentException("Missing $key")

    private fun encode64(value: ByteArray): String =
        Base64.encodeToString(value, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)

    private fun decode64(value: String): ByteArray {
        require(Regex("^[A-Za-z0-9_-]+$").matches(value)) { "Invalid base64url" }
        val decoded = Base64.decode(value, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        require(encode64(decoded) == value) { "Noncanonical base64url" }
        return decoded
    }

    private fun deviceEntry(): KeyStore.PrivateKeyEntry {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getEntry(KEY_ALIAS, null) as? KeyStore.PrivateKeyEntry
        if (existing != null) return existing
        val spec = KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(2048)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_RSA_OAEP)
            .setDigests(KeyProperties.DIGEST_SHA256)
            .build()
        KeyPairGenerator.getInstance("RSA", "AndroidKeyStore").apply { initialize(spec) }.generateKeyPair()
        return store.getEntry(KEY_ALIAS, null) as KeyStore.PrivateKeyEntry
    }

    private fun deviceId(publicKeyDer: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(publicKeyDer).take(8)
            .joinToString("") { "%02X".format(it.toInt() and 0xff) }

    private fun getRegistration(): Map<String, String> {
        val der = deviceEntry().certificate.publicKey.encoded
        val id = deviceId(der)
        return mapOf("code" to "STU1.${encode64(der)}.$id", "deviceId" to id)
    }

    private fun openSession(call: MethodCall): String {
        val actualId = getRegistration()["deviceId"]
        require(text(call, "deviceId") == actualId) { "License does not match this device" }
        val wrapped = decode64(text(call, "wrappedKey"))
        require(wrapped.size == 256) { "Invalid wrapped content key" }
        val parameters = OAEPParameterSpec(
            "SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT
        )
        val cipher = Cipher.getInstance("RSA/ECB/OAEPPadding")
        cipher.init(Cipher.DECRYPT_MODE, deviceEntry().privateKey, parameters)
        val contentKey = cipher.doFinal(wrapped)
        require(contentKey.size == 32) { "Invalid content key" }
        sessions.values.forEach { it.fill(0) }
        sessions.clear()
        val token = encode64(ByteArray(24).also { SecureRandom().nextBytes(it) })
        sessions[token] = contentKey
        return token
    }

    private fun decryptChunk(call: MethodCall): ByteArray {
        val key = sessions[text(call, "session")] ?: throw IllegalStateException("Course session has ended")
        val nonce = bytes(call, "nonce")
        val aad = bytes(call, "aad")
        val data = bytes(call, "data")
        require(nonce.size == 12 && data.size in 17..(CHUNK_BYTES + 16) && aad.size <= 256) {
            "Invalid encrypted chunk"
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        return cipher.doFinal(data)
    }

    private fun closeSession(call: MethodCall) {
        sessions.remove(text(call, "session"))?.fill(0)
    }

    private fun licenseEntry(zip: ZipFile): ZipEntry =
        zip.getEntry("license.json") ?: throw IllegalArgumentException("Course file has no license")

    private fun readLicense(zip: ZipFile): ByteArray {
        val entry = licenseEntry(zip)
        require(!entry.isDirectory && entry.size in 1..MAX_LICENSE_BYTES.toLong()) {
            "License is missing or too large"
        }
        zip.getInputStream(entry).use { input ->
            val buffer = ByteArray(8192)
            val output = ByteArrayOutputStream()
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                require(output.size() + count <= MAX_LICENSE_BYTES) { "License is too large" }
                output.write(buffer, 0, count)
            }
            return output.toByteArray()
        }
    }

    private fun inspectBundle(call: MethodCall): ByteArray =
        ZipFile(File(text(call, "path"))).use { readLicense(it) }

    private data class ExpectedAsset(val path: String, val size: Long, val sha256: String)

    private fun expectedAssets(call: MethodCall): List<ExpectedAsset> {
        val raw = call.argument<List<*>>("assets") ?: throw IllegalArgumentException("Missing assets")
        require(raw.size in 2..512) { "Invalid asset count" }
        val assets = raw.map { value ->
            val item = value as? Map<*, *> ?: throw IllegalArgumentException("Invalid asset")
            val assetPath = item["path"] as? String ?: throw IllegalArgumentException("Missing asset path")
            val size = (item["cipherSize"] as? Number)?.toLong()
                ?: throw IllegalArgumentException("Missing asset size")
            val hash = item["sha256"] as? String ?: throw IllegalArgumentException("Missing asset hash")
            require(ASSET_PATH.matches(assetPath) && size > 16 &&
                Regex("^[0-9a-f]{64}$").matches(hash)) { "Invalid signed asset" }
            ExpectedAsset(assetPath, size, hash)
        }
        require(assets.map { it.path }.toSet().size == assets.size) { "Duplicate asset path" }
        return assets
    }

    private fun importBundle(call: MethodCall): String {
        val zipFile = File(text(call, "path"))
        val folderName = text(call, "folder")
        require(FOLDER_NAME.matches(folderName)) { "Invalid course folder" }
        val signedLicense = bytes(call, "license")
        require(signedLicense.size in 1..MAX_LICENSE_BYTES) { "Invalid license size" }
        val assets = expectedAssets(call)
        val parent = File(filesDir, "courses")
        require(parent.isDirectory || parent.mkdirs()) { "Cannot create course library" }
        val destination = File(parent, folderName)
        if (destination.exists()) return destination.absolutePath
        val staging = File(parent, ".stage-${UUID.randomUUID()}")
        require(staging.mkdir()) { "Cannot create staging directory" }
        try {
            ZipFile(zipFile).use { zip ->
                val allowed = assets.map { it.path }.toSet() + "license.json"
                val names = HashSet<String>()
                val entries = zip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    require(names.add(entry.name) && !entry.isDirectory && entry.name in allowed &&
                        entry.method == ZipEntry.STORED) { "Unexpected or duplicate course entry" }
                    require(names.size <= allowed.size) { "Too many course entries" }
                }
                require(names == allowed) { "Course file is missing an asset" }
                require(MessageDigest.isEqual(readLicense(zip), signedLicense)) {
                    "Course license changed during import"
                }
                File(staging, "license.json").writeBytes(signedLicense)
                require(File(staging, "assets").mkdir()) { "Cannot create asset directory" }
                val buffer = ByteArray(64 * 1024)
                for (asset in assets) {
                    val entry = zip.getEntry(asset.path)
                        ?: throw IllegalArgumentException("Missing encrypted asset")
                    require(entry.size == asset.size) { "Encrypted asset size does not match license" }
                    val digest = MessageDigest.getInstance("SHA-256")
                    var copied = 0L
                    zip.getInputStream(entry).use { input ->
                        FileOutputStream(File(staging, asset.path)).use { output ->
                            while (true) {
                                val count = input.read(buffer)
                                if (count < 0) break
                                copied += count
                                require(copied <= asset.size) { "Encrypted asset exceeds signed size" }
                                output.write(buffer, 0, count)
                                digest.update(buffer, 0, count)
                            }
                        }
                    }
                    val hash = digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                    require(copied == asset.size && hash == asset.sha256) {
                        "Encrypted asset is damaged or incomplete"
                    }
                }
            }
            require(staging.renameTo(destination)) { "Could not finish course import" }
            return destination.absolutePath
        } finally {
            if (staging.exists()) staging.deleteRecursively()
        }
    }

    private fun listBundles(): List<Map<String, Any>> {
        val parent = File(filesDir, "courses")
        return parent.listFiles()?.filter { it.isDirectory && FOLDER_NAME.matches(it.name) }
            ?.mapNotNull { folder ->
                try {
                    val license = File(folder, "license.json")
                    if (!license.isFile || license.length() !in 1..MAX_LICENSE_BYTES.toLong()) null
                    else mapOf("path" to folder.absolutePath, "license" to license.readBytes())
                } catch (_: Exception) { null }
            } ?: emptyList()
    }
}
