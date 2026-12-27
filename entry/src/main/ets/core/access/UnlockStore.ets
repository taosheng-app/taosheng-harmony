import { Distribution, StoreBilling, StoreOffer } from '../modules/StoreBilling';
import { AccessPolicy, RightsSource } from './Access';

// Separate catalog from plans and credit packs. Construct only for a signed-in store
// session, then close on account switch. StoreBilling must verify and deliver before ack.
export class UnlockStore {
  private readonly policy: AccessPolicy;
  private readonly source: RightsSource;
  private readonly billing?: StoreBilling;
  private readonly products: string[];
  private offered: string[] = [];
  private closed: boolean = false;
  private busy: boolean = false;
  private readonly subject: string;

  constructor(policy: AccessPolicy, subject: string, source: RightsSource,
    channel: Distribution, products: string[], billing?: StoreBilling) {
    this.policy = policy;
    this.source = source;
    this.subject = subject;
    this.billing = channel === Distribution.AppGallery ? billing : undefined;
    this.products = products.filter((id: string) => id.trim().length > 0);
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    this.offered = [];
    this.policy.reset();
  }

  async loadOffline(): Promise<boolean> {
    if (this.closed || this.busy || !this.subject) return false;
    this.busy = true;
    try {
      return await this.policy.refresh(this.subject, this.source, true);
    } finally {
      this.busy = false;
    }
  }

  async offers(): Promise<StoreOffer[]> {
    if (this.closed || !this.subject || !this.billing || !this.products.length || this.busy) return [];
    this.busy = true;
    this.offered = [];
    try {
      const rows = await this.billing.offers(this.products.slice());
      if (this.closed) return [];
      const available = rows.filter((row: StoreOffer) => this.products.includes(row.productId) && !!row.price);
      this.offered = available.map((row: StoreOffer) => row.productId);
      return available;
    } finally {
      this.busy = false;
    }
  }

  async purchase(id: string): Promise<boolean> {
    if (!this.offered.includes(id)) return false;
    return this.sync(id);
  }

  async restore(): Promise<boolean> {
    return this.sync('');
  }

  // A true result means a verified snapshot was applied, not that a feature was bought.
  // Only canUse() answers that question. Never grant on a client payment callback.
  private async sync(id: string): Promise<boolean> {
    if (this.closed || !this.subject || !this.billing || this.busy) return false;
    this.busy = true;
    try {
      if (id) await this.billing.purchase(id);
      else await this.billing.reconcile();
      if (this.closed) return false;
      return await this.policy.refresh(this.subject, this.source);
    } finally {
      this.busy = false;
    }
  }
}
