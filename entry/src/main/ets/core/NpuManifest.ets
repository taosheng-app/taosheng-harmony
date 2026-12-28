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

export const Q8_GENERAL: NpuShard[] = [
  { size: 1523436, sha: 'b0ccd21b55fd580abc7a86411249f83c0ac76293382fc5c51ce803e750467d00' },
  { size: 620215, sha: '96a7227219431be15f413ce464cc601028cd9c82acc1f41ea7903161de895ffd' },
  { size: 620489, sha: '7b60f721c36e57f6d1f8a55b9cda07b4f5cb26291be5f0d377da12eea16de39b' },
  { size: 620489, sha: 'bb41f8fd2d2a73125718e5df39b76a2c62178905d6c6c65f3775e69ed440f939' },
  { size: 620489, sha: '354ff08989c5b20e2c26af5bea6d79c650c95f12c7d4c1036e3d666f1e308515' },
  { size: 631596, sha: '72e43013ffd5552892d714d26e5a76f8c0017e58f10e4dc0b69e6882cb95f485' },
  { size: 735342, sha: '46b84dd31a2ac408416511a3962f4b727f816c1c416eeec6c14e6a4f6e12f795' },
];

export const Q8_SHORT: NpuShard[] = [
  { size: 905196, sha: '56164fe3b61eb5e2501aa843a2b801c6c014406bf929d04c02771887406ccc92' },
  { size: 620215, sha: '4438b17ccd61e425a5fe937bb54b220b9c80c26bdcd2d4f1459b566143e6c4c3' },
  { size: 620489, sha: 'd3682bc310d0f227581741e1e3959ce19bbcadc2e2a5913003bd595ab8492ac2' },
  { size: 620489, sha: '58ca849b178a403e03f8d1ec9ee05d00ce5baf5c9626494fc0d5d97f997fb8b7' },
  { size: 620489, sha: 'f3abcab0a4a20e7bb8825b1bc18d4d8aba1006752b69037ec5c68780e669b7bc' },
  { size: 631596, sha: '2374539bbe603184adce2ff2834b21ceeb7e69986024f0f8264a4e971969388c' },
  { size: 735342, sha: '099022cf39af667e9fc432df3f5d29c5a5b3d0f2609682928ea0f53cbe086317' },
];
