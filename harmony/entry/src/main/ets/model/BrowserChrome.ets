export interface TabMode {
  privateMode: boolean;
}

export function countTabs(tabs: TabMode[], privateMode: boolean): number {
  return tabs.filter(tab => tab.privateMode === privateMode).length;
}

export class ToolbarScroll {
  private previous?: number;
  private distance: number = 0;
  private readonly threshold: number;

  constructor(threshold: number = 24) {
    this.threshold = threshold;
  }

  reset(): void {
    this.previous = undefined;
    this.distance = 0;
  }

  rebase(offset: number): void {
    this.previous = Math.max(0, offset);
    this.distance = 0;
  }

  next(offset: number, hidden: boolean): boolean {
    const current = Math.max(0, offset);
    const delta = current - (this.previous ?? current);
    this.previous = current;
    if (current <= 1) {
      this.distance = 0;
      return false;
    }
    if (delta !== 0) {
      this.distance = Math.sign(delta) === Math.sign(this.distance) ? this.distance + delta : delta;
    }
    if (this.distance >= this.threshold || this.distance <= -this.threshold) {
      const hide = this.distance > 0;
      this.distance = 0;
      return hide;
    }
    return hidden;
  }
}
