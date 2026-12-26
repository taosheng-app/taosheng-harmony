import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BASE_LANGUAGE, formatMessage, matchLanguage } from './LocaleCatalog';

/** 四份社区原始简中模板沿用原路径，便于直接对照上游更新。 */
const ORIGINAL: string[] = ['digest', 'ask', 'review', 'merge'];

export class ContentLanguage {
  static current: string = BASE_LANGUAGE;

  static use(tag: string): void {
    ContentLanguage.current = matchLanguage(tag) || BASE_LANGUAGE;
  }

  static file(id: string, locale: string, ext: string = 'md'): string {
    if (!/^[a-z_]+$/.test(id)) {
      throw new Error('Invalid prompt resource name');
    }
    const tag: string = matchLanguage(locale) || BASE_LANGUAGE;
    const root: string = tag === BASE_LANGUAGE && ORIGINAL.includes(id) ? '' : 'prompts/' + tag + '/';
    return root + id + '.' + ext;
  }
}

/** 一个请求（含分批、重试和出处修复）共用同一份语言资源。只缓存应用自带的模板。 */
export class PromptPack {
  readonly locale: string;
  private readonly ctx: common.Context;
  private readonly labels: Record<string, string>;
  private static readonly builtins: Map<string, string> = new Map();

  constructor(ctx: common.Context, locale: string = ContentLanguage.current) {
    this.ctx = ctx;
    this.locale = matchLanguage(locale) || BASE_LANGUAGE;
    this.labels = JSON.parse(this.read('expressions', 'json')) as Record<string, string>;
  }

  private read(id: string, ext: string): string {
    const key: string = ContentLanguage.file(id, this.locale, ext);
    const cached: string | undefined = PromptPack.builtins.get(key);
    if (cached !== undefined) {
      return cached;
    }
    const bytes: Uint8Array = this.ctx.resourceManager.getRawFileContentSync(key);
    const value: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
    if (!value.trim()) {
      throw new Error('Empty language resource: ' + key);
    }
    PromptPack.builtins.set(key, value);
    return value;
  }

  text(key: string, args: string[] = []): string {
    const pattern: string = this.labels[key];
    if (typeof pattern !== 'string') {
      throw new Error('Missing expression: ' + key);
    }
    return args.length > 0 ? formatMessage(pattern, args) : pattern;
  }

  template(id: string): string {
    return this.read(id, 'md');
  }

  /** 仅展开模板里的变量一次。规则和原话中遇到同名占位符时原样保留。 */
  static fill(template: string, variables: Record<string, string>): string {
    return template.replace(/\{\{([A-Z_]+)\}\}/g, (raw: string, name: string): string => {
      const value: string = variables[name];
      return typeof value === 'string' ? value : raw;
    });
  }
}
