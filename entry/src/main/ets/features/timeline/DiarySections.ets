/** Always keep the date picker first. Previously generated cards can outlive their source. */
export class DiarySections {
  static order(empty: boolean, review: boolean, events: number, cards: number): string[] {
    const rows = ['strip'];
    if (empty && cards === 0 && events === 0 && !review) {
      rows.push('empty');
      return rows;
    }
    if (review) rows.push('review');
    else if (events > 0) rows.push('makeReview');
    if (cards > 0 || events > 0) rows.push('cards');
    return rows;
  }
}
