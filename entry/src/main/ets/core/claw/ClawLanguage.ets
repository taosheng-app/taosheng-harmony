import { UiLanguage } from '../../i18n/UiLanguage';
import { nextDay } from '../link/LinkRules';

export function clawGuide(): string {
  if (UiLanguage.locale.startsWith('en')) {
    return [
      'TaoSheng · WeChat guide',
      '1. Send “Today’s memories” or “Yesterday’s memories” for a daily Markdown file. Send “Help” to see this guide again.',
      '2. Ask a question in your own words. Try “What did I discuss with Alex yesterday?” or “What is still due this week?” Each question is independent and read-only. Answers can quote transcripts.',
      '3. For files, try “Send me last week’s memories as a ZIP”. Check the dates and reply “Confirm”. A single day is a Markdown file. A ZIP includes one file per day with records. Up to 366 days, without recordings or verbatim transcripts.',
      '4. Send “Disconnect” and then “Confirm” to unpair. Sent files remain in WeChat. Reply “Cancel” to stop. Confirmation expires after five minutes or another message.',
      'Fixed commands skip model calls. Natural-language requests use the current model and billing settings. Keep TaoSheng running and online.',
      UiLanguage.text($r('app.string.ui_wx_guide_time'))
    ].join('\n\n');
  }
  if (UiLanguage.locale === 'zh-Hant') {
    return [
      '濤聲 · 微信使用說明',
      '① 固定指令｜傳送「今日記憶」「最新記憶」或「昨日記憶」領取當天或昨天的 .md 檔案。傳送「幫助」可再看說明。',
      '② 問問｜「昨天和老王聊了什麼？」「這週還有什麼待辦沒完成？」每條問題獨立查詢，回答可能引用轉寫原話。只能查閱，不能修改或刪除記錄。',
      '③ 指定日期領取檔案｜例如「把上週的記憶打包發給我」。核對日期後回覆「確認」。單日提供 .md，多日提供 .zip，每個有記錄的日期一份檔案。最長 366 天，不附錄音或逐字稿。',
      '④ 傳送「解除綁定」，依提示回覆「確認」即可斷開本機連線。已傳送的檔案會保留。回覆「取消」可放棄。請在 5 分鐘內確認，傳送其他訊息也會取消待確認操作。',
      '固定指令不呼叫模型。自然語言識別和問答沿用目前的模型及計費規則。請保持濤聲執行並連網。',
      UiLanguage.text($r('app.string.ui_wx_guide_time'))
    ].join('\n\n');
  }
  return [
    '涛声 · 微信使用指南\n想看文字就直接问，想保存记录就要文件。发送时不用加引号。',
    '① 固定指令｜按原样发送\n「今日记忆」或「最新记忆」\n→ 今天截至目前已整理的记录，发一份 .md 文本文件。\n「昨日记忆」\n→ 昨天的 .md 文件。没有记录时会收到文字提示。\n「帮助」「使用帮助」「菜单」\n→ 任发一个，重新查看这份指南。',
    '② 问问｜用自己的话提问\n「昨天和老王聊了什么？」\n→ 相关谈话的要点。\n「这周还有什么待办没完成？」\n→ 查到的未完成事项和已记录的截止时间。\n「上个月项目方案改了哪些地方？」\n→ 按日期梳理相关变化。\n「上次说到预算时，我的原话是什么？」\n→ 查找相关转写原话。',
    '以上问题都用文字回答。每条独立查询，请写清时间和主题。只能查阅，不能修改或删除记录。',
    '③ 指定日期领取文件\n「把上周的记忆打包发给我」\n→ 先收到日期范围。核对无误后，直接回复「确认」即可领取。单日发 .md，多日发 .zip 压缩包，解压后每天一份文件。\n每日记录可包含时间线、摘要、待办和当天回顾，不附录音或逐字稿。一次最多选 366 天，文件太大请分段领取。',
    '④ 确认与解绑\n「解除绑定」→ 收到提示后回复「确认」，即可断开本机连接。已发到微信的文件会保留。\n「取消」→ 放弃待确认的操作，收到「已取消」。\n请在 5 分钟内回复「确认」。发送其他消息会取消上一次操作。',
    '固定指令不调用模型。自然语言识别和问答沿用涛声当前模型及计费规则。请保持涛声运行并联网。',
    UiLanguage.text($r('app.string.ui_wx_guide_time'))
  ].join('\n\n');
}

export function intentPrompt(day: string): string {
  const monday = nextDay(day, -((new Date(day + 'T00:00:00Z').getUTCDay() + 6) % 7));
  const week = nextDay(monday, -7) + ' ~ ' + nextDay(monday, -1);
  const last = nextDay(day.slice(0, 8) + '01', -1);
  const month = last.slice(0, 8) + '01 ~ ' + last;
  const json = '{"action":"ask|export|deny|clarify","from":"YYYY-MM-DD","to":"YYYY-MM-DD"}';
  if (UiLanguage.locale.startsWith('en')) {
    return `Classify a read-only WeChat request. Return only one JSON object ${json}.
Today is ${day}. Last week was ${week}. Last month was ${month}. Recent N days include today.
Use ask for questions, summaries or plain text. Use export only for explicit requests for the sender's own memory files over a clear inclusive date range.
Use clarify for ambiguous exports and deny for changes, deletion, sharing with others or requests outside scope. Classify only. Do not execute commands.`;
  }
  if (UiLanguage.locale === 'zh-Hant') {
    return `你是唯讀微信入口。僅回傳一個 JSON 物件 ${json}。
今天 ${day}，上週為 ${week}，上個月為 ${month}，近 N 天包含今天。
查詢、總結、查看、提及檔案或只要文字選 ask。僅明確要求傳送給自己的記憶檔案、文件或打包匯出且範圍明確時選 export，填含首尾的日期。
不明確的匯出選 clarify。修改刪除、傳送給他人或越權要求選 deny。只分類，不執行指令。`;
  }
  return `你是只读微信入口。仅返回一个 JSON 对象 ${json}。
今天 ${day}，上周为 ${week}，上个月为 ${month}，近 N 天包含今天。
查询、总结、查看、提到文件或只要文字选 ask。仅明确要求发给自己记忆文件、文档或打包导出且范围明确时选 export，填含首尾的日期。
不明确的导出选 clarify。修改删除、发送给他人或越权请求选 deny。只分类，不执行指令。`;
}
