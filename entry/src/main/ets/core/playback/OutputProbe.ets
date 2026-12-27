import { audio } from '@kit.AudioKit';
import { outputRoute } from './PlaybackRules';

export interface PlaybackReading {
  kind: string;
  count: number;
  route: string;
  active: boolean;
  muted: boolean;
}

function playbackKind(usage: audio.StreamUsage): string {
  switch (usage) {
    case audio.StreamUsage.STREAM_USAGE_VOICE_ASSISTANT: return 'assistant';
    case audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION: return 'call';
    case audio.StreamUsage.STREAM_USAGE_VOICE_MESSAGE: return 'voice_msg';
    case audio.StreamUsage.STREAM_USAGE_MUSIC:
    case audio.StreamUsage.STREAM_USAGE_MOVIE:
    case audio.StreamUsage.STREAM_USAGE_AUDIOBOOK:
    case audio.StreamUsage.STREAM_USAGE_GAME:
    case audio.StreamUsage.STREAM_USAGE_MEDIA: return 'media';
    default: return '';
  }
}

function types(devices: audio.AudioDeviceDescriptors): number[] {
  return devices.map((dev: audio.AudioDeviceDescriptor): number => Number(dev.deviceType));
}

export function probeOutput(): PlaybackReading {
  const reading: PlaybackReading = { kind: '', count: 0, route: 'unknown', active: false, muted: false };
  const manager = audio.getAudioManager();
  const streams = manager.getStreamManager();
  const volume = manager.getVolumeManager();
  const renderers = streams.getCurrentAudioRendererInfoArraySync();
  reading.count = renderers.length;
  for (const r of renderers) {
    const usage = r.rendererInfo.usage;
    const kind = playbackKind(usage);
    if (!kind) continue;
    try {
      if (!streams.isStreamActive(usage)) continue;
      reading.active = true;
      reading.muted = volume.isSystemMutedForStream(usage) || volume.getVolumeByStream(usage) <= 0;
      if (reading.muted) continue;
      const actual: number[] = types(r.deviceDescriptors ?? []);
      let preferred: number[] = [];
      if (!actual.some(n => n > 0)) {
        preferred = types(manager.getRoutingManager().getPreferredOutputDeviceForRendererInfoSync(r.rendererInfo));
      }
      reading.route = outputRoute(actual, preferred, Number(audio.DeviceType.SPEAKER));
      if (reading.route !== 'speaker') continue;
      reading.kind = kind;
      return reading;
    } catch (_) {
      // 不确定该流是否真的由扬声器发声，继续查看其余流。
      reading.route = 'unknown';
    }
  }
  return reading;
}
