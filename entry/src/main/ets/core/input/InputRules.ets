/** 音频端口只在本次连接有效。名称可变、也可重名，不用于跨连接认人。 */
export interface InputPort {
  id: number;
  type: string;
  address: string;
  name: string;
}

export interface InputEntry {
  key: string;
  name: string;
  enabled: boolean;
}

export interface InputPlan {
  choice: string;
  order: InputEntry[];
}

export interface InputRoute {
  key: string;
  port: InputPort;
}

export const INPUT_TYPES: string[] = ['usb', 'wired', 'other'];

export function defaultPlan(): InputPlan {
  const entries = INPUT_TYPES.map((type: string): InputEntry => ({ key: type, name: '', enabled: true }));
  return { choice: 'auto', order: entries };
}

export function readPlan(raw: string): InputPlan {
  const plan = JSON.parse(raw) as InputPlan;
  if (typeof plan.choice !== 'string' || (plan.choice !== 'auto' && plan.choice !== 'phone' && !/^card:[a-z0-9-]{1,80}$/.test(plan.choice)) ||
    !Array.isArray(plan.order)) throw new Error('invalid_input');
  const seen = new Set<string>();
  for (const e of plan.order) {
    if (!e || typeof e.key !== 'string' || typeof e.name !== 'string' || typeof e.enabled !== 'boolean' ||
      seen.has(e.key) || (!INPUT_TYPES.includes(e.key) && !/^bt:[a-z0-9-]{1,96}$/.test(e.key))) {
      throw new Error('invalid_input');
    }
    seen.add(e.key);
  }
  if (INPUT_TYPES.some((type: string): boolean => !seen.has(type))) throw new Error('incomplete_input');
  return plan;
}

export function deviceKey(port: InputPort): string {
  const key = port.address.toLowerCase().replace(/[: -]/g, '');
  if (!/^[a-z0-9]{6,80}$/.test(key) || /^(0+|f+|020000000000)$/.test(key)) return '';
  return 'bt:' + key;
}

export function rankInputs(plan: InputPlan, ports: InputPort[], prior: InputRoute[],
  newKey: () => string): InputRoute[] {
  const out: InputRoute[] = [];
  for (const port of ports) {
    if (port.type !== 'bt') {
      out.push({ key: port.type, port: port });
      continue;
    }
    const old = prior.find((route: InputRoute): boolean => route.port.type === 'bt' && route.port.id === port.id);
    const stable = deviceKey(port);
    const key = stable || old?.key || 'bt:' + newKey();
    if (old && old.key !== key && !deviceKey(old.port) && stable) {
      // 同一端口在取得蓝牙权限后才暴露地址。沿用用户在匿名端口设置的顺序和开关。
      const before = plan.order.findIndex((e: InputEntry): boolean => e.key === old.key);
      const known = plan.order.findIndex((e: InputEntry): boolean => e.key === key);
      if (before >= 0) {
        if (known < 0) plan.order[before].key = key;
        else plan.order.splice(before, 1);
      }
    }
    let saved = plan.order.find((e: InputEntry): boolean => e.key === key);
    if (!saved) {
      saved = { key: key, name: port.name, enabled: false };
      plan.order.push(saved);
    } else if (port.name && saved.name !== port.name) {
      saved.name = port.name;
    }
    if (!out.some((item: InputRoute): boolean => item.key === key)) out.push({ key: key, port: port });
  }
  return out;
}

export function chooseInput(plan: InputPlan, routes: InputRoute[]): InputRoute | undefined {
  if (plan.choice === 'auto') {
    for (const e of plan.order) {
      if (!e.enabled) continue;
      const route = routes.find((r: InputRoute): boolean => r.key === e.key);
      if (route) return route;
    }
  }
  return routes.find((r: InputRoute): boolean => r.key === 'phone');
}

export function editInput(plan: InputPlan, key: string, action: string,
  routes: InputRoute[], actual: string): boolean {
  const index = plan.order.findIndex((e: InputEntry): boolean => e.key === key);
  if (index < 0) return false;
  const entry = plan.order[index];
  if (action === 'forget') {
    if (!key.startsWith('bt:') || (key === actual || actual === 'bt') || routes.some((r: InputRoute): boolean => r.key === key)) return false;
    plan.order.splice(index, 1);
  } else if (action === 'up' && index > 0) {
    plan.order[index] = plan.order[index - 1];
    plan.order[index - 1] = entry;
  } else if (action === 'toggle') {
    entry.enabled = !entry.enabled;
  } else return false;
  return true;
}
