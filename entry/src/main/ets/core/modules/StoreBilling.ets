/** 发行方式由构建决定。远端目录不能修改发行方式。 */
export enum Distribution {
  Direct = 'direct',
  AppGallery = 'appGallery'
}

export const DISTRIBUTION: Distribution = Distribution.Direct;

/** 商店适配器负责取得本地化价格、发起购买和补单。由服务端验单并确认发放，客户端只刷新钱包。 */
export interface StoreOffer {
  productId: string;
  price: string;
}

export interface StoreBilling {
  offers(productIds: string[]): Promise<StoreOffer[]>;
  purchase(productId: string): Promise<void>;
  reconcile(): Promise<void>;
}
