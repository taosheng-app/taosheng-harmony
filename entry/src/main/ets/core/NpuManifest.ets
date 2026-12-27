// SenseVoiceSmall · FunAudioLLM / FunASR, Alibaba Group. OM conversion by a327173196.
// Pin each shard independently of the remote branch. Update only from a verified handoff.
export interface NpuShard {
  size: number;
  sha: string;
}

export const GENERAL: NpuShard[] = [
  { size: 127646492, sha: 'ad55dd412b7338b07c704c37a30baa74474d05b034f8c5dcc5175b06d8ec53c8' },
  { size: 126448359, sha: '5556d7de6551ca62e16717b47fe67a26d81597488f9bdb657cc193e63f084182' },
  { size: 126448633, sha: 'c74c56ffabec7ef979c21794c7d92b261f88894d336ece0340a64718d9aa75b6' },
  { size: 126448633, sha: 'c44d319ee7024ed7ea055e810b5978e655dbdf7e3a9889606a208929fabeaedb' },
  { size: 126448633, sha: '63b3feeb671063829dbd289d35a92c03638adc9d89fffe3d31dc86ffa1745005' },
  { size: 126459740, sha: '942914145255c87e39ea85b68afc80c35fca54be88a5eb15be95a9bdf33176f6' },
  { size: 177876072, sha: 'afc1e7b6a5bda5e66f7ac31194707ca11fcd789e28d2f814aabdc123e4d55a22' },
];
export const SHORT: NpuShard[] = [
  { size: 127028252, sha: 'b3a2f9731bbb9e30e7c6c9719d75b2d94104d069f2fc14e83752d9c332f60eb2' },
  { size: 126448359, sha: 'ec5cf3dc4e5ba834b842299959ba3aa3d6f1a351f6998af528b2c5cfedc3fa43' },
  { size: 126448633, sha: '5943017c339a757b4a028801119dc670197971df155bfc293db8f3172d06b82d' },
  { size: 126448633, sha: 'd2e88604c46650017951deb539ffbe36a7453d02ea48f0fc212043679b928c1f' },
  { size: 126448633, sha: '2de3f2902d76b6894c4c9163a2659db41f31d3e91fe5e6445088e6a2a275417f' },
  { size: 126459740, sha: '6a2a658ef8168b0ee65ccad06eb6838a7333b50c180665f3c9b57b91c6724e39' },
  { size: 177876072, sha: 'c6c2d16533de6f53e01e54757a2426f4d4455336ac3be72a463f4bd7f47498c7' },
];
