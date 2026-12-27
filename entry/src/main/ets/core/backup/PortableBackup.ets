import { NativeSnapshot } from './NativeSnapshot';
import { exportMemories } from './ExportMemories';
import { exportSleep } from './SleepRows';
import { exportContext } from './ContextRows';
import { exportSkillRows } from './SkillRows';
import { exportAssets } from './SkillAssets';
import { exportCollections } from './ExportCollections';
import { exportConversations } from './ConversationRows';
import { exportRecordingHistory } from './RecordingHistory';
import { exportScreenHistory } from './ScreenHistory';
import { exportSpeakers } from './VoiceprintRows';
import { exportPreferences } from './ExportPreferences';
import { VolumeWriter } from './VolumeWriter';

export class PortableBackup {
  static async write(snapshot: string, work: string, dest: string, password: string): Promise<number> {
    const data = new NativeSnapshot(snapshot);
    const writer = new VolumeWriter(work);
    const prefs = exportPreferences(data, password.length > 0);
    exportSpeakers(data, writer, password.length > 0);
    const links = await exportMemories(data, writer);
    exportCollections(data, writer, links);
    await exportContext(data, writer, links);
    await exportScreenHistory(data, writer);
    await exportRecordingHistory(data, writer);
    exportConversations(data, writer, links);
    exportSleep(data, writer);
    exportAssets(data, writer);
    exportSkillRows(data, writer);
    return await writer.close(dest, prefs, password);
  }
}
