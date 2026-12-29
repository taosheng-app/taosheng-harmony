import { batteryInfo, power, thermal } from '@kit.BasicServicesKit';
import { hidebug } from '@kit.PerformanceAnalysisKit';

// 仅决定本地 CPU 识别器线程上限，不改 VAD、录音、说话人模型或 NPU 图。
export function cpuLimit(configured: number, automatic: boolean, capturing: boolean): number {
  if (capturing || (!automatic && configured <= 1)) return 1;
  try {
    const state = batteryInfo.chargingStatus;
    const plugged = state === batteryInfo.BatteryChargeState.ENABLE || state === batteryInfo.BatteryChargeState.FULL;
    if (!plugged && (automatic || !(batteryInfo.batterySOC > 20))) return 1;
    const level = thermal.getLevel();
    if (power.getPowerMode() !== power.DevicePowerMode.MODE_NORMAL ||
      !(level >= 0 && level < thermal.ThermalLevel.WARM)) return 1;
    const availableKB = Number(hidebug.getSystemMemInfo().availableMem);
    if (!(availableKB >= 1024 * 1024)) return 1;
    if (automatic) return availableKB >= 2 * 1024 * 1024 ? 2 : 1;
    return configured === 4 && plugged && availableKB >= 2 * 1024 * 1024 ? 4 : 2;
  } catch (_) {
    return 1;
  }
}
