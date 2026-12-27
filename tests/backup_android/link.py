"""Run the Android peer's own format and receiver code on synthetic input only."""
from pathlib import Path
import sys

repo, dest = map(Path, sys.argv[1:3])
src = repo / 'app/src'
cipher = (src / 'main/java/app/resound/link/LinkCipher.kt').read_text()
test = (src / 'test/java/app/resound/link/AgentLink348Test.kt').read_text()
keys = cipher[cipher.index('internal class LinkKeys('):].split('\n}\n', 1)[0] + '\n}\n'
verify = test[test.index('internal val vectorKeys'):test.index('class AgentLink348Test')]
(dest / 'LinkReader.kt').write_text('''@file:OptIn(ExperimentalStdlibApi::class)
package app.resound.link
import java.io.*
import java.security.MessageDigest
import java.util.zip.ZipInputStream
import javax.crypto.*
import javax.crypto.spec.*
import org.json.JSONObject
''' + keys + verify + r'''
fun main(args: Array<String>) {
    val updates = verified(System.`in`.readNBytes(args[1].toInt()))
    val info = JSONObject(String(updates, Charsets.UTF_8)).getJSONArray("packs").getJSONObject(0)
    val sealed = System.`in`.readBytes()
    require(info.getString("id") == args[0] && info.getInt("bytes") == sealed.size)
    val archive = verified(sealed)
    val id = vectorKeys.pack("digest", "2026-12-14", MessageDigest.getInstance("SHA-256").digest(archive))
    require(id == args[0])
    val encoded = ByteArrayOutputStream()
    vectorKeys.encrypt(encoded,vectorKeys.iv(id)){ it.write(archive) }
    require(sealed.contentEquals(encoded.toByteArray()))
    ZipInputStream(ByteArrayInputStream(archive)).use { stream ->
        require(stream.nextEntry.name == "days/2026-12-16.md")
        require(String(stream.readBytes(), Charsets.UTF_8) == "景色 · 音乐会 🌏\n".repeat(20000))
        require(stream.nextEntry.name == "manifest.json")
        require(JSONObject(String(stream.readBytes())).getInt("v") == 1)
        require(stream.nextEntry.name == "stats.json")
        require(stream.nextEntry == null)
    }
}
''')
