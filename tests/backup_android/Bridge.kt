// JVM adapters for the Android repository's actual volume and Room row codecs.
// All file I/O is confined to the temporary directory containing synthetic data.
package app.resound.backup

import org.json.*
import java.io.File
import java.util.zip.*
import java.util.UUID
import java.security.MessageDigest
import java.time.*
import java.sql.*
import javax.crypto.*
import javax.crypto.spec.*
import java.security.SecureRandom
import kotlin.coroutines.*

const val SQLITE_DATA_INTEGER = 1
const val SQLITE_DATA_FLOAT = 2
const val SQLITE_DATA_TEXT = 3
const val SQLITE_DATA_NULL = 5
class Context(val db: PooledConnection)
class BackupFailure(val human:String) : Exception(human)
class BackupSummary(vararg val info: Any?)
object FailureNotes { fun record(where:String,e:Throwable) { throw AssertionError(where,e) } }
object LocalPromptTemplates { val ids = listOf("digest","review","ask","merge","night_week","things") }
class VolumeStore(val root:File) {
    fun read(path:String,copy:File):Boolean {
        val f = File(root,path)
        if (!f.exists()) return false
        f.copyTo(copy, overwrite = true)
        return true
    }
}
fun volumePath(path:String) = legacyVolumePath(path)

class SQLiteStatement(val rs: ResultSet) {
    val columnNames get() = (1..rs.metaData.columnCount).map { rs.metaData.getColumnLabel(it) }
    fun step() = rs.next()
    fun getLong(i:Int) = rs.getLong(i+1)
    fun getDouble(i:Int) = rs.getDouble(i+1)
    fun getText(i:Int):String = rs.getString(i+1)
    fun getBlob(i:Int):ByteArray = rs.getBytes(i+1)
    fun isNull(i:Int) = rs.getObject(i+1) == null
    fun getColumnType(i:Int) = when (rs.getObject(i+1)) {
        null -> SQLITE_DATA_NULL
        is String -> SQLITE_DATA_TEXT
        is Long, is Int -> SQLITE_DATA_INTEGER
        is Float, is Double -> SQLITE_DATA_FLOAT
        is ByteArray -> 4
        else -> error("unexpected SQLite type")
    }
}
class PooledConnection(private val db:Connection) {
    fun <T> usePrepared(sql:String, args:Array<out Any?> = emptyArray(), run:(SQLiteStatement)->T):T =
        db.prepareStatement(sql).use { query ->
            args.forEachIndexed { n,v -> query.setObject(n+1, v) }
            query.executeQuery().use { result -> run(SQLiteStatement(result)) }
        }
    fun executeSql(sql:String,args:Array<out Any?> = emptyArray()) {
        db.prepareStatement(sql).use { query ->
            args.forEachIndexed { n,v -> query.setObject(n+1, v) }
            query.execute()
        }
    }
}
fun <T> immediate(block:suspend ()->T):T {
    var outcome: Result<T>? = null
    block.startCoroutine(object:Continuation<T> {
        override val context = EmptyCoroutineContext
        override fun resumeWith(result:Result<T>) { outcome = result }
    })
    return requireNotNull(outcome).getOrThrow()
}

fun main(argv:Array<String>) {
    val root = File(argv.first())
    val pass = File(root,"synthetic-password").readText().ifEmpty { null }
    val imported = File(root,"from-harmony")
    val source = File(root,"harmony.zip")
    check(DayVolumes.isBundle(source))
    DayVolumes.unzip(source, imported, ::volumePath)
    DriverManager.getConnection("jdbc:sqlite:"+File(root,"capture.db").absolutePath).use { conn ->
        val db = PooledConnection(conn)
        val context = Context(db)
        val work = File(root,"android-read").apply { mkdirs() }
        DayVolumes.restore(context, VolumeStore(imported), work, File(root,"verified"), null, pass)
        val state = DayVolumes.readState(VolumeStore(imported),work,null,pass)!!
        val settings = JSONObject(File(state.directory, "settings.json").readText())
        for (store in settings.keySet()) for (key in settings.getJSONObject(store).keySet()) {
            require(PreferenceBackupPolicy.setting(store, key)) { "ignored preference $store.$key" }
        }
        fun setting(group: String, key: String, type: String): Any = settings.getJSONObject(group).getJSONObject(key).run {
            require(getString("type")==type)
            get("value")
        }
        require(setting("digest","timePoints","string")=="460,1290")
        require(setting("transcribe","localLanguage","string")=="en")
        require(setting("marks","beforeMillis","long")==85000)
        require(setting("quick_prefs","pauseMinutes","int")==12)
        require(setting("review","dailyAtMinutes","int")==21*60+35)
        require(setting("review","pushEnabled","boolean")==false)
        require(setting("env-sound","specialSounds","boolean")==false)
        require(JSONObject(setting("night","settings","string") as String).getJSONArray("windows").length()==3)
        require(!settings.toString().contains("private-only") && !settings.toString().contains("synthetic-test-value"))
        val secretFile = JSONObject(File(state.directory,"secrets.json").readText())
        if (pass == null) {
            require(!settings.has("llm-providers") && secretFile.length()==0)
        } else {
            require(secretFile.length()==1 && secretFile.getJSONObject("digest-secrets").length()==1)
            require(secretFile.getJSONObject("digest-secrets").getString("key-test-model")=="synthetic-test-value")
            require(setting("llm-providers","activeId","string")=="test-model")
        }
        val rows = immediate { DayVolumeRows.write(File(root,"jsonl"),null,true) { sql,args,read ->
            db.usePrepared(sql,args,read)
        } }
        val output = File(root,"android-write").apply { mkdirs() }
        val days = JSONArray()
        val suffix = if (pass == null) "" else ".enc"
        for ((date,data) in rows) {
            if (date == "state") continue
            val dir = File(root,"rows-$date").apply { mkdirs() }
            data.copyTo(File(dir, "rows.jsonl"))
            val zip = File(root,"$date.zip")
            DayVolumes.zip(dir,zip)
            val item = BackupEncryption.prepare(zip, pass)
            val path = "days/resound-day-$date.zip$suffix"
            item.copyTo(File(output,path))
            days.put(JSONObject().put("path",path).put("size",item.length()).put("date",date)
                .put("sha256",BackupArchive.sha(item)).put("fingerprint",BackupArchive.sha(data)).put("schema",46))
        }
        val stateDir = File(root,"fresh-state")
        state.directory.copyRecursively(stateDir)
        rows.getValue("state").copyTo(File(stateDir,"rows.jsonl"), overwrite=true)
        val files = JSONArray()
        for (file in stateDir.walkTopDown().filter { it.isFile && it.name!="manifest.json" }) {
            files.put(JSONObject().put("path",file.relativeTo(stateDir).invariantSeparatorsPath)
                .put("size",file.length()).put("sha256",BackupArchive.sha(file)))
        }
        val manifest = state.manifest.put("days",days).put("files",files)
        File(stateDir,"manifest.json").writeText(DayVolumeRows.canonical(manifest))
        val archive = File(root, "state.zip")
        DayVolumes.zip(stateDir,archive)
        BackupEncryption.prepare(archive,pass).copyTo(File(output,"resound-state.zip$suffix"))
        DayVolumes.zip(output, File(root,"android.zip"))
        check(DayVolumes.isBundle(File(root,"android.zip")))
    }
}
