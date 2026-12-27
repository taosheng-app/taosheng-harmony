// Build-time composition. No remote response or user preference can enable an omitted service.
export enum Part {
  Official = 'official',
  Speech = 'official_asr',
  Digest = 'official_digest',
  Ask = 'official_ask',
  Purchases = 'purchases',
  MiniPurchase = 'mini_purchase',
  WeChat = 'wechat',
  Agent = 'agent',
  Models = 'custom_model',
  Npu = 'accelerate',
  Voiceprint = 'voiceprint',
  Environment = 'environment',
  Sleep = 'sleep',
  Location = 'location',
  Recorder = 'recorder',
  BackupCloud = 'cloud_backup',
  Push = 'push',
  Update = 'update',
  Feedback = 'feedback',
  Skills = 'skills'
}

const ACCOUNT_PARTS: Part[] = [Part.Speech, Part.Digest, Part.Ask, Part.Purchases, Part.MiniPurchase,
  Part.WeChat, Part.Agent];

export class ModuleSet {
  private disabled: Part[];

  constructor(excluded: Part[]) {
    this.disabled = excluded.slice();
  }

  has(part: Part): boolean {
    if (this.disabled.includes(part)) return false;
    if (ACCOUNT_PARTS.includes(part) && this.disabled.includes(Part.Official)) return false;
    return part !== Part.MiniPurchase || !this.disabled.includes(Part.Purchases);
  }

  feature(key: string): boolean {
    switch (key) {
      case 'auto_push': return this.has(Part.Push);
      case 'cloud_schedule': return this.has(Part.BackupCloud);
      default: return !this.disabled.some((part: Part) => part === key);
    }
  }

  purpose(group: string): boolean {
    if (group === 'asr') return this.has(Part.Speech);
    if (group === 'ask') return this.has(Part.Ask);
    return group === 'digest' && this.has(Part.Digest);
  }

  route(name: string): boolean {
    const key = name.startsWith('pages/') ? name.slice(6) : name;
    switch (key) {
      case 'OfficialPage': return this.has(Part.Official);
      case 'AgentLinkPage': return this.has(Part.Agent);
      case 'VoiceprintPage': return this.has(Part.Voiceprint);
      case 'FeedbackPage': return this.has(Part.Feedback);
      case 'UpdatePage': return this.has(Part.Update);
      case 'env': return this.has(Part.Environment);
      case 'devices': return this.has(Part.Recorder);
      case 'night': return this.has(Part.Sleep);
      case 'location': return this.has(Part.Location);
      case 'push': return this.has(Part.Push);
      case 'skills': return this.has(Part.Skills);
      case 'model': return this.has(Part.Models) || this.has(Part.Digest) || this.has(Part.Ask);
      default: return true;
    }
  }

  // Feedback shares the transport but has its own enablement and consent.
  request(path: string): boolean {
    const route = path.split('?')[0];
    if (route === '/v1/feedback' || route.startsWith('/v1/feedback/')) return this.has(Part.Feedback);
    if (route.startsWith('/v1/link/')) return this.has(Part.Agent);
    if (route.startsWith('/v1/claw/')) return this.has(Part.WeChat);
    if (route === '/v1/store/code') return this.has(Part.MiniPurchase);
    if (route === '/v1/redeem') return this.has(Part.Purchases);
    return this.has(Part.Official);
  }

  speechSources(): string[] {
    const list: string[] = [];
    if (this.has(Part.Speech)) list.push('official');
    list.push('local');
    if (this.has(Part.Models)) list.push('doubao', 'custom');
    return list;
  }
}

// Keep one explicit composition per build. An empty exclusion list preserves existing behavior.
export const Modules = new ModuleSet([]);
