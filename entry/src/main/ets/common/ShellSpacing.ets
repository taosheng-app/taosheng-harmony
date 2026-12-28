/** Distances in vp. Only compensate for space outside the content window. */
export class ShellSpacing {
  static titlePadding(systemTop: number): number {
    return Math.max(12, Math.min(22, 60 - systemTop));
  }

  static dockMargin(systemBottom: number): number {
    return Math.max(6, Math.min(14, 33 - systemBottom));
  }

  static contentBottom(margin: number, keyboard: boolean): number {
    return keyboard ? 0 : 52 + margin + 10;
  }
}
