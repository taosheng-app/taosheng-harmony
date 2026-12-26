#!/usr/bin/env python3
"""静态核对界面文案、内置提示词、协议字段和 HAP 中的模板文件。"""

import json
import re
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ETS = ROOT / 'entry/src/main/ets'
RES = ETS.parent / 'resources'
RAW = RES / 'rawfile'
PACKS = RAW / 'prompts'
ORIGINAL = {'ask', 'digest', 'merge', 'review'}
FIXED = {
    'ask': ['[无需记录]', '[^n]'],
    'ask_tools': ['[无需记录]', '[^n]', 'item_status', 'create_item', 'event_star', 'item_due', 'propose_change'],
    'digest': ['会议|上课|闲聊|电话|独白|媒体|其他', '待办|约定|灵感|关键信息|决定|知识', '我要做|我答应别人',
               '平静|愉快|兴奋|焦虑|烦躁|低落|生气|疲惫|紧张', 'done_hints', 'item_id', 'line_id', 'evidence'],
    'merge': ['会议|上课|闲聊|电话|独白|媒体|其他', '平静|愉快|兴奋|焦虑|烦躁|低落|生气|疲惫|紧张', '"merged"'],
    'review': ['一句话', '发生了什么', '待办', '值得留意', '灵感', '心力', '"eventId"', '"brief"'],
    'speech': ['⌨ 语音输入'],
    'skill_card': ['"cards"', '"entity"', '"nothing_reason"', 'Quotes', 'evidence'],
    'skill_draft': ['"skill"', '"ask"', 'AfterDigest', 'MeOnly', 'includeLines', 'maxCardsPerDay'],
    'script': ['"organized"', '"verbatim"'],
}


def load_json(path):
    def unique(pairs):
        obj = dict(pairs)
        if len(obj) != len(pairs):
            raise ValueError(f'{path} 有重复字段')
        return obj
    return json.loads(path.read_text(encoding='utf-8'), object_pairs_hook=unique)


def texts(folder):
    result = {}
    for p in sorted(folder.glob('*.json')):
        for row in load_json(p).get('string', []):
            key, val = row['name'], row['value']
            if key in result or not isinstance(val, str) or not val.strip():
                raise ValueError(f'{p} 有空值或重复键 {key}')
            result[key] = val
    return result


def same_fields(reference, translated, name):
    if reference.keys() != translated.keys():
        raise ValueError(f'{name} 与基础语言的字段差异 {sorted(reference.keys() ^ translated.keys())}')
    for key, text in reference.items():
        if not translated[key].strip() or placeholders(text) != placeholders(translated[key]):
            raise ValueError(f'{name} 缺少内容或占位符不符 {key}')


def placeholders(text):
    return Counter(re.findall(r'\{\d+\}|\{\{[A-Z_]+\}\}', text))


def check_languages(hap=None):
    source = (ETS / 'i18n/LocaleCatalog.ets').read_text(encoding='utf-8')
    locales = re.findall(r"tag: '([^']+)', resources: '([^']+)'", source)
    base_match = re.search(r"BASE_LANGUAGE: string = '([^']+)'", source)
    if not locales or base_match is None or len(dict(locales)) != len(locales):
        raise ValueError('无法读取语言目录或语言重复')
    base = base_match[1]
    if dict(locales).get(base) != 'base':
        raise ValueError('默认语言需对应 base')
    reference = texts(RES / 'base/element')
    app = texts(ROOT / 'AppScope/resources/base/element')
    expressions = load_json(PACKS / base / 'expressions.json')
    templates = {p.stem: p for p in sorted((PACKS / base).glob('*.md'))}
    templates.update({n: RAW / (n + '.md') for n in ORIGINAL})
    for tag, folder in locales:
        same_fields(reference, texts(RES / folder / 'element'), folder)
        same_fields(app, texts(ROOT / 'AppScope/resources' / folder / 'element'), folder)
        pack = PACKS / tag
        items = [pack / 'expressions.json']
        labels = load_json(items[0])
        same_fields(expressions, labels, tag)
        found = {p.stem for p in pack.glob('*.md')}
        if tag == base:
            found.update(ORIGINAL)
        if found != templates.keys():
            raise ValueError(f'{tag} 提示词清单不一致 {sorted(found ^ templates.keys())}')
        for key, original in templates.items():
            path = original if tag == base else pack / original.name
            items.append(path)
            content = path.read_text(encoding='utf-8')
            if not content.strip() or placeholders(content) != placeholders(original.read_text(encoding='utf-8')):
                raise ValueError(f'{path} 模板为空或缺少变量')
            for marker in FIXED.get(key, []):
                if marker not in content:
                    raise ValueError(f'{path} 缺少协议标识 {marker}')
            if key == 'digest' and labels['digest_section'] not in content:
                raise ValueError(f'{path} 找不到插入用户指令的位置')
        if hap is not None:
            for path in items:
                name = 'resources/rawfile/' + path.relative_to(RAW).as_posix()
                if hap.read(name) != path.read_bytes():
                    raise ValueError(f'{name} 与源模板不一致')
    used = set()
    for path in ETS.rglob('*.ets'):
        content = path.read_text(encoding='utf-8')
        used.update(re.findall(r"\$r\(['\"]app\.string\.(ui_[A-Za-z0-9_]+)['\"]", content))
    if used - reference.keys():
        raise ValueError(f'文案键不存在 {sorted(used - reference.keys())}')
    ui = sum(k.startswith('ui_') for k in reference)
    print(f'OK  {len(locales)} 种语言，每种 {ui} 条界面资源、{len(templates)} 个内置模板、{len(expressions)} 条生成文案')


if __name__ == '__main__':
    try:
        check_languages()
    except (KeyError, ValueError, OSError) as exc:
        sys.exit(f'语言资源检查失败，{exc}')
