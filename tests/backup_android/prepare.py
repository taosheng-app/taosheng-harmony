"""Build a host interoperability test from the user's local Android checkout.

No Android sources are modified or downloaded. Only the temporary work directory
contains the extracted source and the synthetic Room database.
"""
from pathlib import Path
import json
import sqlite3
import sys

android, root = map(Path, sys.argv[1:3])
app = android / 'app/src/main/java/app/resound'
common = android / 'shared/src/commonMain/kotlin/app/resound'
target = root / 'Bridge.kt'


def source(name):
    return (app / 'backup' / (name + '.kt')).read_text()


def section(text, start, stop=None):
    pos = text.index(start)
    end = text.index(stop, pos + len(start)) if stop else len(text)
    return text[pos:end]


def bridge():
    rows = source('DayVolumeRows')
    store = source('VolumeStore')
    day = source('DayVolumes')
    settings = source('BackupSettings')
    policy = (common / 'backup/PreferenceBackupPolicy.kt').read_text()
    search = (common / 'search/SearchIndex.kt').read_text()
    body = [
        Path(__file__).with_name('Bridge.kt').read_text(),
        section(source('BackupEncryption'), 'internal object BackupEncryption'),
        section(store, 'private val dayVolume', 'internal fun volumePath'),
        section(store, 'internal fun legacyVolumePath', 'internal class DirectoryVolumeStore'),
        section(policy, 'object PreferenceBackupPolicy', '    fun stringValue') + '\n}',
        'internal object BackupSettings {',
        section(settings, '    val prefs', '    // 默认本机'),
        section(settings, '    fun secrets(text:', '    fun recoveryCode('),
        section(settings, '    fun validate(', '    fun apply(') + '\n}',
        section(source('BackupArchive'), 'internal object BackupArchive', '    fun snapshot(') + '\n}',
        section(search, 'object SearchTokens', 'object SearchIndex'),
        'object SearchIndex {\n' + section(search, '    fun install(execute:'),
        section(rows, 'internal object DayVolumeRows', '    fun write(source: File'),
        section(rows, '    suspend fun write(directory:', '    fun rebuild('),
        # Android's Room connection setup and file placement have no JVM
        # equivalent. Keep its row insertion and actual FTS installation.
        """
    fun rebuild(context: Context, destination: File, version: Int, state: File, days: List<File>,
        onProgress: (String) -> Unit = {}) {
        val db = context.db
        require(version in 1..53)
        db.executeSql("PRAGMA foreign_keys=OFF")
        db.executeSql("BEGIN")
        immediate {
            insert(db, state, true)
            days.forEach { insert(db, it, false) }
        }
        SearchIndex.install({ sql -> db.executeSql(sql) }, true)
        db.usePrepared("PRAGMA foreign_key_check") { check(!it.step()) }
        db.usePrepared("PRAGMA integrity_check") { check(it.step() && it.getText(0)=="ok") }
        db.executeSql("COMMIT")
    }
}
""",
        section(day, 'internal object DayVolumes', '    private fun referencedRecoveries('),
        section(day, '    private fun fetch(', '    fun export(context:'),
        section(day, '    fun isBundle(file:'),
    ]
    target.write_text('\n'.join(body))
    (root / 'Base64.kt').write_text("""
package android.util
object Base64 {
    const val NO_WRAP = 2
    fun decode(data:String,flags:Int):ByteArray = java.util.Base64.getDecoder().decode(data)
    fun encodeToString(data:ByteArray,flags:Int):String = java.util.Base64.getEncoder().encodeToString(data)
}
""")


def init_db():
    data = json.loads((android / 'shared/schemas/app.resound.data.CaptureDatabase/53.json').read_text())
    with sqlite3.connect(root / 'capture.db') as db:
        for table in data['database']['entities']:
            for statement in [table, *table.get('indices', [])]:
                db.execute(statement['createSql'].replace('${TABLE_NAME}', table['tableName']))
        db.execute("PRAGMA user_version=53")


if len(sys.argv) > 3 and sys.argv[3] == 'db':
    init_db()
else:
    bridge()
