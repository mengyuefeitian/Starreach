export class LegalBlock {
  kind: string;
  text: string;
  label: string;
  id: string;

  constructor(id: string, kind: string, text: string, label: string = '') {
    this.id = id;
    this.kind = kind;
    this.text = text;
    this.label = label;
  }
}

function cleanInlineMarkdown(input: string): string {
  return input
    .replace(/\*\*/g, '')
    .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
    .replace(/\x60/g, '')
    .trim();
}

export function parseLegalDocument(raw: string): LegalBlock[] {
  const lines = raw.split(/\r?\n/);
  const blocks: LegalBlock[] = [];
  let index = 0;
  let skippedTitle = false;

  for (let i = 0; i < lines.length; i++) {
    const trimmed = lines[i].trim();
    if (!trimmed) {
      continue;
    }
    if (!skippedTitle && trimmed.startsWith('# ')) {
      skippedTitle = true;
      continue;
    }
    // Skip markdown table separator rows like | --- | --- |
    if (/^\|[\s:\-|]+\|$/.test(trimmed)) {
      continue;
    }
    if (trimmed.startsWith('### ')) {
      blocks.push(new LegalBlock('b' + (index++), 'h3', cleanInlineMarkdown(trimmed.slice(4))));
    } else if (trimmed.startsWith('## ')) {
      blocks.push(new LegalBlock('b' + (index++), 'h2', cleanInlineMarkdown(trimmed.slice(3))));
    } else if (trimmed.startsWith('# ')) {
      blocks.push(new LegalBlock('b' + (index++), 'h2', cleanInlineMarkdown(trimmed.slice(2))));
    } else if (trimmed.startsWith('- ')) {
      blocks.push(new LegalBlock('b' + (index++), 'bullet', cleanInlineMarkdown(trimmed.slice(2))));
    } else if (trimmed.startsWith('|') && trimmed.endsWith('|')) {
      const cells = trimmed.slice(1, -1).split('|').map(cell => cleanInlineMarkdown(cell));
      if (cells.length >= 2) {
        if (cells[0] === '功能' || cells[0] === '权限或授权') {
          continue;
        }
        blocks.push(new LegalBlock('b' + (index++), 'row', cells.slice(1).join(' · '), cells[0]));
      } else {
        blocks.push(new LegalBlock('b' + (index++), 'text', cleanInlineMarkdown(trimmed)));
      }
    } else {
      blocks.push(new LegalBlock('b' + (index++), 'text', cleanInlineMarkdown(trimmed)));
    }
  }
  return blocks;
}
