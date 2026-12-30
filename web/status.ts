// 修改此檔後執行 tsc -p web，產生供瀏覽器使用的 status.js。
const metricKeys = [
  'load', 'cpu', 'network_rx', 'network_tx', 'network_in', 'network_out',
  'memory_used', 'memory_total', 'swap_used', 'swap_total', 'hdd_used', 'hdd_total',
] as const;

type Identity = { name: string; type: string; location: string };
type Offline = Identity & { online4: false; online6: false };
type Online = Identity & ({ online4: true; online6: boolean } | { online4: false; online6: true })
  & { uptime: string } & Record<typeof metricKeys[number], number>;
type Server = Online | Offline;
type Snapshot = { servers: Server[]; updated: number | string };
type Color = 'green' | 'blue' | 'yellow' | 'red';

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

function isServer(value: unknown): value is Server {
  if (!isObject(value) || typeof value.name !== 'string' || typeof value.type !== 'string' ||
      typeof value.location !== 'string' || typeof value.online4 !== 'boolean' ||
      typeof value.online6 !== 'boolean') return false;
  if (!value.online4 && !value.online6) return true;
  return typeof value.uptime === 'string' && metricKeys.every(key => Number.isFinite(value[key]));
}

function isSnapshot(value: unknown): value is Snapshot {
  return isObject(value) && (typeof value.updated === 'string' || typeof value.updated === 'number') &&
    Number.isFinite(Number(value.updated)) && Array.isArray(value.servers) && value.servers.every(isServer);
}

function isOnline(server: Server): server is Online {
  return server.online4 || server.online6;
}

function element<T extends HTMLElement>(selector: string, kind: new () => T): T {
  const node = document.querySelector(selector);
  if (!(node instanceof kind)) throw new Error(selector);
  return node;
}

const table = element('table', HTMLTableElement);
const rows = element('#servers', HTMLTableSectionElement);
const message = element('#message', HTMLElement);
const staleNotice = element('#stale', HTMLElement);
const count = element('#count', HTMLElement);
const updated = element('#updated', HTMLElement);
const tooltip = element('#statistics', HTMLElement);
const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'];
const highUsage = 75;
interface RowView {
  cells: HTMLCollectionOf<HTMLTableCellElement>;
  label: HTMLSpanElement;
  down: HTMLSpanElement;
  up: HTMLSpanElement;
}

const views: RowView[] = [];
let servers: Server[] = [];
let activeCell: HTMLTableCellElement | null = null;

function bytes(value: number): string {
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return `${value.toFixed(unit ? 1 : 0)} ${units[unit]}`;
}

function hideStats() {
  activeCell?.removeAttribute('aria-describedby');
  activeCell = null;
  tooltip.hidden = true;
}

function connection(protocol: string, online: boolean) {
  const line = document.createElement('span');
  line.className = online ? 'connected' : 'disconnected';
  line.textContent = `${protocol}：${online ? '在線' : '離線'}`;
  return line;
}

function capacity(used: number, total: number, scale: number): string {
  return `已用 ${bytes(used * scale)}\n剩餘 ${bytes((total - used) * scale)}\n總計 ${bytes(total * scale)}`;
}

function metricDetails(cell: HTMLTableCellElement, server: Online): string {
  switch (cell.cellIndex) {
    case 7:
      return `流量合計\n${bytes(server.network_in + server.network_out)}`;
    case 8:
      return `CPU 使用率 ${cell.textContent}\n系統負載 ${server.load.toFixed(2)}`;
    case 9: {
      const swap = server.swap_total
        ? `已用 ${bytes(server.swap_used * 1024)} / 共 ${bytes(server.swap_total * 1024)}`
        : '未啟用';
      return `記憶體 ${cell.textContent}\n${capacity(server.memory_used, server.memory_total, 1024)}\n交換空間：${swap}`;
    }
    case 10:
      return `硬碟 ${cell.textContent}\n${capacity(server.hdd_used, server.hdd_total, 1048576)}`;
    default:
      throw new Error('未知統計欄位');
  }
}

function showStats(cell: HTMLTableCellElement) {
  const row = cell.closest('tr');
  if (!row || !cell.hasAttribute('tabindex')) return;
  const server = servers[row.sectionRowIndex];
  if (cell.cellIndex === 1) {
    tooltip.replaceChildren(connection('IPv4', server.online4), connection('IPv6', server.online6));
  } else if (isOnline(server)) {
    tooltip.textContent = metricDetails(cell, server);
  } else {
    return;
  }
  if (activeCell !== cell) {
    activeCell?.removeAttribute('aria-describedby');
    activeCell = cell;
    cell.setAttribute('aria-describedby', tooltip.id);
  }
  tooltip.hidden = false;
  const rect = cell.getBoundingClientRect();
  const left = rect.left + (rect.width - tooltip.offsetWidth) / 2;
  tooltip.style.left = `${Math.max(8, Math.min(left, innerWidth - tooltip.offsetWidth - 8))}px`;
  const above = rect.top - tooltip.offsetHeight - 6;
  const below = Math.min(rect.bottom + 6, innerHeight - tooltip.offsetHeight - 8);
  tooltip.style.top = `${above >= 8 ? above : Math.max(8, below)}px`;
}

document.addEventListener('keydown', event => {
  if (event.key === 'Escape') hideStats();
});
window.addEventListener('scroll', () => {
  if (activeCell && activeCell === document.activeElement) showStats(activeCell);
  else hideStats();
}, true);
window.addEventListener('resize', hideStats);

function clearMetric(cell: HTMLTableCellElement) {
  if (activeCell === cell) hideStats();
  cell.removeAttribute('tabindex');
  cell.textContent = '–';
}

function setBar(bar: HTMLElement, text: string, level: number, color: Color) {
  if (bar.textContent !== text) bar.textContent = text;
  bar.style.setProperty('--level', `${level}%`);
  bar.style.setProperty('--fill', `var(--${color})`);
}

function meter(cell: HTMLTableCellElement, value: number) {
  if (!Number.isFinite(value)) return clearMetric(cell);
  cell.tabIndex = 0;
  const level = Math.max(0, Math.min(100, Math.round(value)));
  let bar = cell.querySelector('span');
  if (!bar) {
    bar = document.createElement('span');
    bar.className = 'meter';
    cell.replaceChildren(bar);
  }
  setBar(bar, `${level}%`, level, value >= 90 ? 'red' : value >= highUsage ? 'yellow' : 'green');
}

function speed(bar: HTMLElement, rate: number) {
  const kib = rate / 1024;
  const color = kib <= 100 ? 'green' : kib < 1024 ? 'blue' : kib < 10240 ? 'yellow' : 'red';
  const level = rate > 0 ? Math.min(100, Math.max(5, 25 * Math.log10(1 + kib))) : 0;
  setBar(bar, `${bytes(rate)}/s`, level, color);
}

function renderStatus(label: HTMLElement, server: Online, memory: number, disk: number) {
  const swapHigh = server.swap_total > 0 && 100 * server.swap_used / server.swap_total >= highUsage;
  if (server.load > 1 || server.cpu >= highUsage || memory >= highUsage || disk >= highUsage || swapHigh) {
    label.className = 'high';
    label.textContent = server.load > 1 ? '高負載' : '高用量';
  } else if (server.load >= 0.5) {
    label.className = 'normal';
    label.textContent = '正常';
  } else {
    label.className = 'low';
    label.textContent = '低負載';
  }
}

function addRow(): RowView {
  const row = rows.insertRow();
  for (let i = 0; i < table.rows[0].cells.length; i++) row.insertCell();
  const label = document.createElement('span');
  row.cells[0].append(label);
  const down = document.createElement('span');
  const up = document.createElement('span');
  down.className = up.className = 'meter';
  row.cells[1].tabIndex = 0;
  for (const i of [1, 7, 8, 9, 10]) {
    const cell = row.cells[i];
    cell.onmouseenter = cell.onfocus = () => showStats(cell);
    cell.onmouseleave = cell.onblur = () => {
      if (activeCell === cell) hideStats();
    };
  }
  return {cells: row.cells, label, down, up};
}

function updateRow(server: Server, index: number) {
  const {cells, label, down, up} = views[index] ??= addRow();
  const online = isOnline(server);
  cells[1].textContent = server.name;
  cells[1].classList.toggle('disconnected', !online);
  cells[2].textContent = server.type;
  cells[3].textContent = server.location;
  cells[5].classList.toggle('overloaded', online && server.load > 1);
  if (!online) {
    label.className = 'offline';
    label.textContent = '維護中';
    for (let i = 4; i < cells.length; i++) clearMetric(cells[i]);
    return;
  }
  const memory = 100 * server.memory_used / server.memory_total;
  const disk = 100 * server.hdd_used / server.hdd_total;
  renderStatus(label, server, memory, disk);
  cells[4].textContent = server.uptime;
  cells[5].textContent = server.load.toFixed(2);
  if (!down.parentNode) cells[6].replaceChildren(down, ' / ', up);
  speed(down, server.network_rx);
  speed(up, server.network_tx);
  cells[7].tabIndex = 0;
  cells[7].textContent = `${bytes(server.network_in)} / ${bytes(server.network_out)}`;
  meter(cells[8], server.cpu);
  meter(cells[9], memory);
  meter(cells[10], disk);
}

async function refresh() {
  try {
    const response = await fetch('json/stats.json', {cache: 'no-store', signal: AbortSignal.timeout(10000)});
    if (!response.ok) throw new Error(response.statusText);
    const data: unknown = await response.json();
    if (!isSnapshot(data)) throw new Error('節點資料格式錯誤');
    const time = new Date(Number(data.updated) * 1000);
    servers = data.servers;
    servers.forEach(updateRow);
    while (views.length > servers.length) {
      rows.deleteRow(-1);
      views.pop();
    }
    table.hidden = !servers.length;
    if (activeCell) {
      if (activeCell.isConnected) showStats(activeCell);
      else hideStats();
    }
    let online = 0;
    for (const server of servers) if (isOnline(server)) online++;
    count.textContent = `在線 ${online} / ${servers.length} 個節點`;
    updated.textContent = `最後更新 ${time.toLocaleTimeString('zh-TW', {hour12: false})}`;
    staleNotice.classList.toggle('visible', Date.now() - time.getTime() > 15000);
    message.classList.remove('error');
    message.textContent = servers.length ? '' : '尚無節點';
  } catch {
    staleNotice.classList.remove('visible');
    message.className = 'error';
    message.textContent = '無法取得最新狀態，正在重新連線…';
  } finally {
    setTimeout(refresh, 1500);
  }
}

refresh();
