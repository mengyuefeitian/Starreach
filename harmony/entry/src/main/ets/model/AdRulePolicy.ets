export class RuleSource {
  id: string;
  title: string;
  description: string;
  address: string;
  enabled: boolean;

  constructor(id: string, title: string, description: string, address: string, enabled: boolean) {
    this.id = id;
    this.title = title;
    this.description = description;
    this.address = address;
    this.enabled = enabled;
  }
}

const subscriptionHost = 'https://easylist-downloads.adblockplus.org/';
export const ruleSources: RuleSource[] = [
  new RuleSource('easylist', 'EasyList', '英文及国际网站', 'https://easylist.to/easylist/easylist.txt', true),
  new RuleSource('china', 'EasyList China', '中文网站补充规则', subscriptionHost + 'easylistchina.txt', true),
  new RuleSource('anti', '反规避规则', 'ABP 常规请求及元素规则', subscriptionHost + 'abp-filters-anti-cv.txt', true),
  new RuleSource('local', '星域站点补充', 'IPPure 等站点的专项规则', '', true),
  new RuleSource('acceptable', '可接受的广告', '放行名单内的广告', subscriptionHost + 'exceptionrules.txt', false)
];

export class RuleMetadata {
  version: string;
  updated: string;

  constructor(version: string, updated: string) {
    this.version = version;
    this.updated = updated;
  }
}

export function readRuleMetadata(source: string): RuleMetadata {
  const version = source.match(/^! Version: ([\w.-]{1,40})\s*$/m)?.[1];
  if (!/^\[Adblock Plus \d+\.\d+\]\r?\n/.test(source) || !version ||
    !/^\s*[^!\[\s][^\r\n]*$/m.test(source)) {
    throw new Error('Invalid filter subscription');
  }
  const timestamp = version.match(/^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})$/);
  const date = source.match(/^! Last modified: ([^\r\n]{1,80})$/m)?.[1] ??
    (timestamp ? timestamp[1] + '-' + timestamp[2] + '-' + timestamp[3] + ' ' +
      timestamp[4] + ':' + timestamp[5] + ' UTC' : '');
  return new RuleMetadata(version, date);
}

function standardRules(source: string, exceptionsOnly: boolean): string[] {
  return source.split(/\r?\n/).filter(line => {
    if (!line || line.startsWith('!') || line.startsWith('[')) {
      return false;
    }
    if (exceptionsOnly && !line.startsWith('@@') && !line.includes('#@#')) {
      return false;
    }
    return !/#(?:@)?[?$%]#|#\$\?#|:has-text\(|:-abp-|:xpath\(|:matches-|\$[^\s]*\b(?:rewrite|csp|addheader|header|sitekey|redirect|removeparam|permissions|replace)(?:=|,|$)/i.test(line);
  });
}

export function compileRules(blocking: string[], anti: string, acceptable: string): string {
  const rules: Set<string> = new Set();
  for (const source of blocking) {
    for (const rule of source.split(/\r?\n/)) {
      if (rule && !rule.startsWith('!') && !rule.startsWith('[')) {
        rules.add(rule);
      }
    }
  }
  for (const rule of standardRules(anti, false)) {
    // The matching ABP scriptlets are unavailable in ArkWeb. Hiding these
    // containers alone also hides YouTube's own skip and preview controls.
    if (!/(^|[.,])youtube\.com(?:,|##)[^\r\n]*(?:#player-ads|\.video-ads|ytlr-ad-skip-or-preview|\.ytp-ad-skip)/i.test(rule)) {
      rules.add(rule);
    }
  }
  for (const rule of standardRules(acceptable, true)) {
    rules.add(rule);
  }
  return '[Adblock Plus 2.0]\n' + Array.from(rules).join('\n') + '\n';
}
