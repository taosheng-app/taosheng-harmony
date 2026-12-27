import { Distribution, DISTRIBUTION, StoreOffer, StoreBilling } from '../modules/StoreBilling';
import { Modules, Part } from '../modules/Modules';
import { ServiceFailure, ServiceNotice } from './OfficialWire';
import { Wallet, validAmount } from './Wallet';
import { OfficialSession } from './OfficialSession';

export interface Product {
  id: string;
  name: string;
  priceFen: number;
  credits?: number;
  bonusCredits?: number;
  kind?: string;
  tier?: string;
  tierName?: string;
  tierRank?: number;
  periods?: number;
  creditsPerPeriod?: number;
  periodLabel?: string;
  usageRow?: string;
  usageLine?: string;
  badge?: string;
  featured?: boolean;
}

interface PurchaseTarget {
  target?: string;
  url?: string;
  note?: string;
}

interface Display {
  showPurchase?: boolean;
  showPrices?: boolean;
  showPeriods?: boolean;
  showBadges?: boolean;
}

export interface Storefront {
  planTitle?: string;
  packTitle?: string;
  planNote?: string;
  packNote?: string;
  refundNote?: string;
  upgradeNote?: string;
  usageNote?: string;
  rules?: string[];
  redeemLabel?: string;
  display?: Display;
  purchase?: PurchaseTarget;
}

export interface Catalog {
  notices?: ServiceNotice[];
  payments: string[];
  minutesPerCredit?: Record<string, number>;
  products: Product[];
  storefront?: Storefront;
}

export interface Listing {
  product: Product;
  price: string;
  badge: string;
  period: string;
}

export interface StoreView {
  plans: Listing[];
  packs: Listing[];
  bind: boolean;
  redeem: boolean;
  miniProgram: boolean;
  web: string;
  native: boolean;
  labels: Storefront;
}

export function emptyStore(): StoreView {
  return { plans: [], packs: [], bind: false, redeem: false, miniProgram: false, web: '', native: false, labels: {} };
}

export function safeWebsite(url: string): string {
  if (typeof url !== 'string' || url.length > 2048 ||
    !/^https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?(?:[/?#][^\s\\]*)?$/.test(url)) return '';
  return url;
}

export function catalog(raw: string): Catalog {
  const item = JSON.parse(raw) as Catalog;
  if (!item || !Array.isArray(item.products) || !Array.isArray(item.payments)) throw new ServiceFailure('INVALID_REPLY');
  const seen = new Set<string>();
  for (const p of item.products) {
    if (!p || typeof p.id !== 'string' || !p.id || seen.has(p.id) || !validAmount(p.priceFen) ||
      !validAmount(p.credits ?? 0) || !validAmount(p.creditsPerPeriod ?? 0) || !validAmount(p.bonusCredits ?? 0) ||
      (p.kind && p.kind !== 'plan' && p.kind !== 'pack')) throw new ServiceFailure('INVALID_REPLY');
    seen.add(p.id);
  }
  return item;
}

function price(fen: number): string {
  return '¥' + (fen / 100).toFixed(2).replace(/\.00$/, '');
}

function list(view: StoreView, products: Product[], offers: StoreOffer[], shop: boolean): void {
  const flags = view.labels.display;
  const periods = shop || (!view.miniProgram && flags?.showPeriods !== false);
  const used = new Set<string>();
  const ordered = products.slice().sort((a: Product, b: Product): number =>
    ((a.tierRank ?? 0) - (b.tierRank ?? 0)) || ((a.periods ?? 0) - (b.periods ?? 0)));
  for (const p of ordered) {
    const native = offers.find((e: StoreOffer) => e.productId === p.id);
    if (shop && !native?.price) continue;
    const item: Listing = { product: p,
      price: shop ? native?.price ?? '' : (view.miniProgram || flags?.showPrices === false ? '' : price(p.priceFen)),
      badge: !view.miniProgram && flags?.showBadges !== false ? p.badge ?? '' : '',
      period: periods ? p.periodLabel ?? '' : '' };
    if (p.kind !== 'plan') {
      view.packs.push(item);
      continue;
    }
    if (!periods && p.tier && used.has(p.tier)) continue;
    if (p.tier) used.add(p.tier);
    view.plans.push(item);
  }
}

/** 商店渠道未配置、查价失败或取消时不降级到外部购买。账户绑定独立于支付。 */
export class Checkout {
  private readonly channel: Distribution;
  private readonly billing?: StoreBilling;
  private offered: string[] = [];
  private busy: boolean = false;

  constructor(channel: Distribution = DISTRIBUTION, billing?: StoreBilling) {
    this.channel = channel;
    this.billing = billing;
  }

  async view(wallet: Wallet, data?: Catalog): Promise<StoreView> {
    this.offered = [];
    const out = emptyStore();
    if (!Modules.has(Part.Official)) return out;
    out.bind = wallet.features.includes('miniProgramStore');
    if (!Modules.has(Part.Purchases)) return out;
    const products = data?.products ?? [];
    if (this.channel === Distribution.AppGallery) {
      if (!this.billing || !products.length) return out;
      const offers = await this.billing.offers(products.map((p: Product) => p.id));
      list(out, products, offers, true);
      this.offered = out.plans.concat(out.packs).map((p: Listing) => p.product.id);
      out.native = this.offered.length > 0;
      return out;
    }
    out.labels = data?.storefront ?? {};
    out.redeem = !data || data.payments.includes('redeem');
    const target = out.labels.purchase?.target ?? 'miniProgram';
    out.miniProgram = Modules.has(Part.MiniPurchase) && out.bind && target === 'miniProgram';
    if (out.redeem && target === 'web') out.web = safeWebsite(out.labels.purchase?.url ?? '');
    if (target !== 'miniProgram' || Modules.has(Part.MiniPurchase)) list(out, products, [], false);
    return out;
  }

  external(view: StoreView, kind: string): void {
    if (!Modules.has(Part.Purchases) || (kind === 'miniProgram' && !Modules.has(Part.MiniPurchase))) {
      throw new ServiceFailure('FEATURE_DISABLED');
    }
    if (this.channel !== Distribution.Direct ||
      !(kind === 'redeem' && view.redeem || kind === 'miniProgram' && view.miniProgram ||
        kind === 'web' && !!safeWebsite(view.web))) throw new ServiceFailure('FEATURE_DISABLED');
  }

  async purchase(id: string): Promise<void> {
    if (!Modules.has(Part.Purchases)) throw new ServiceFailure('FEATURE_DISABLED');
    if (this.channel !== Distribution.AppGallery || !this.billing || !this.offered.includes(id) || this.busy) {
      throw new ServiceFailure('FEATURE_DISABLED');
    }
    this.busy = true;
    try {
      await this.billing.purchase(id);
    } finally {
      this.busy = false;
    }
  }

  async reconcile(): Promise<void> {
    if (!Modules.has(Part.Purchases)) return;
    if (this.channel === Distribution.AppGallery && this.billing && !this.busy) await this.billing.reconcile();
  }
}

export async function readCatalog(api: OfficialSession): Promise<Catalog> {
  return catalog(await api.readPublic('/v1/catalog'));
}
