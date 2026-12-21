export function advanceDisplayProgress(current: number, reported: number): number {
  if (reported >= 100) {
    return 100;
  }
  const eased = Math.min(94, current + Math.max(0.2, (94 - current) * 0.045));
  return Math.max(current, eased, reported);
}

export function mergeLoadProgress(current: number, reported: number): number {
  return Math.max(current, Math.min(100, Math.max(0, reported)));
}

export class WebTouchTracker {
  private startedAt: number = -1;
  private x: number = 0;
  private y: number = 0;
  private horizontal: number = 0;
  private vertical: number = 0;
  private dragging: boolean = false;

  start(x: number, y: number, time: number): void {
    this.startedAt = time;
    this.x = x;
    this.y = y;
    this.horizontal = 0;
    this.vertical = 0;
    this.dragging = false;
  }

  move(x: number, y: number): boolean {
    if (this.startedAt < 0) {
      return false;
    }
    this.horizontal = Math.max(this.horizontal, Math.abs(this.x - x));
    this.vertical = Math.max(this.vertical, Math.abs(this.y - y));
    this.dragging = this.dragging || (this.vertical >= 24 && this.vertical >= this.horizontal);
    return this.dragging;
  }

  cancel(): void {
    this.startedAt = -1;
  }

  finish(x: number, y: number, time: number): string {
    if (this.startedAt < 0) {
      return '';
    }
    const dragged = this.move(x, y);
    const duration = time - this.startedAt;
    this.cancel();
    if (dragged) {
      return 'scroll';
    }
    return duration <= 350 && this.horizontal <= 9 && this.vertical <= 9 ? 'tap' : '';
  }
}
