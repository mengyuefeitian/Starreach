interface BookmarkTreeRecord {
  id: string;
  parent: string;
  title: string;
  address: string;
}

export class BookmarkFolderChoice {
  id: string;
  label: string;
  title: string;
  depth: number;

  constructor(id: string, label: string, title: string, depth: number) {
    this.id = id;
    this.label = label;
    this.title = title;
    this.depth = depth;
  }
}

export function bookmarkFolders(records: BookmarkTreeRecord[]): BookmarkFolderChoice[] {
  const children = new Map<string, BookmarkTreeRecord[]>();
  for (const record of records) {
    if (record.address || !record.id) {
      continue;
    }
    const siblings = children.get(record.parent) ?? [];
    siblings.push(record);
    children.set(record.parent, siblings);
  }
  const choices = [new BookmarkFolderChoice('', '全部书签', '全部书签', 0)];
  const seen = new Set<string>();
  const walk = (parent: string, path: string, depth: number): void => {
    for (const folder of children.get(parent) ?? []) {
      if (seen.has(folder.id)) {
        continue;
      }
      seen.add(folder.id);
      const label = path ? path + ' / ' + folder.title : folder.title;
      choices.push(new BookmarkFolderChoice(folder.id, label, folder.title, depth));
      walk(folder.id, label, depth + 1);
    }
  };
  walk('', '', 0);
  return choices;
}

export function removeBookmarkFolder<T extends BookmarkTreeRecord>(records: T[], id: string, removeContents: boolean,
  reparent: (record: T, parent: string) => T): T[] {
  const folder = records.find(record => record.id === id && !record.address);
  if (!folder) {
    return records;
  }
  if (!removeContents) {
    return records.filter(record => record.id !== id)
      .map(record => record.parent === id ? reparent(record, folder.parent) : record);
  }
  const children = new Map<string, string[]>();
  for (const record of records) {
    const siblings = children.get(record.parent) ?? [];
    siblings.push(record.id);
    children.set(record.parent, siblings);
  }
  const removed = new Set<string>();
  const pending = [id];
  while (pending.length) {
    const current = pending.pop()!;
    if (!removed.has(current)) {
      removed.add(current);
      for (const child of children.get(current) ?? []) {
        pending.push(child);
      }
    }
  }
  return records.filter(record => !removed.has(record.id));
}
