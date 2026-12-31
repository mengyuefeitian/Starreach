interface SuggestionRecord {
  id: string;
  title: string;
  address: string;
}

const LIMIT = 5;

// 网址（去掉协议和 www.）或标题以输入开头的排前面，其次才是中间包含
function startsAs(record: SuggestionRecord, query: string): boolean {
  const address = record.address.toLowerCase();
  return address.startsWith(query) || address.replace(/^[a-z]+:\/\/(www\.)?/, '').startsWith(query) ||
    record.title.toLowerCase().startsWith(query);
}

function ranked<T extends SuggestionRecord>(records: T[], query: string, skip: Set<string>): T[] {
  const first: T[] = [];
  const rest: T[] = [];
  const seen = new Set<string>();
  for (const record of records) {
    // 书签文件夹没有网址
    if (!record.address || skip.has(record.address) || seen.has(record.address) ||
      !(record.address + record.title).toLowerCase().includes(query)) {
      continue;
    }
    seen.add(record.address);
    (startsAs(record, query) ? first : rest).push(record);
  }
  return first.concat(rest).slice(0, LIMIT);
}

export function suggestBookmarks<T extends SuggestionRecord>(bookmarks: T[], input: string): T[] {
  const query = input.trim().toLowerCase();
  return query ? ranked(bookmarks, query, new Set<string>()) : [];
}

export function suggestHistory<T extends SuggestionRecord>(history: T[], shown: T[], input: string): T[] {
  const query = input.trim().toLowerCase();
  const skip = new Set<string>(shown.map((item: T) => item.address));
  return query ? ranked(history, query, skip) : history.slice(0, LIMIT);
}
