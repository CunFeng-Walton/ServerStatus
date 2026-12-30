const table = document.querySelector('table');
const rows = document.querySelector('#servers');
const message = document.querySelector('#message');
const count = document.querySelector('#count');
const updated = document.querySelector('#updated');
const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'];

function bytes(value) {
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return `${value.toFixed(unit ? 1 : 0)} ${units[unit]}`;
}

const tooltip = document.querySelector('#statistics');
let activeCell;

function hideStats() {
  activeCell?.removeAttribute('aria-describedby');
  activeCell = null;
  tooltip.hidden = true;
}

function showStats(cell) {
  if (!cell.hasAttribute('tabindex')) return;
  if (activeCell !== cell) {
    hideStats();
    activeCell = cell;
    cell.setAttribute('aria-describedby', tooltip.id);
  }
  const server = cell.parentNode.server;
  const level = cell.textContent;
  if (cell.cellIndex === 8) {
    tooltip.textContent = `CPU 使用率 ${level}\n系統負載 ${server.load.toFixed(2)}`;
  } else {
    const memory = cell.cellIndex === 9;
    const scale = memory ? 1024 : 1048576;
    const used = (memory ? server.memory_used : server.hdd_used) * scale;
    const total = (memory ? server.memory_total : server.hdd_total) * scale;
    tooltip.textContent = `${memory ? '記憶體' : '硬碟'} ${level}\n已用 ${bytes(used)}\n剩餘 ${bytes(total - used)}\n總計 ${bytes(total)}`;
  }
  tooltip.hidden = false;
  const rect = cell.getBoundingClientRect();
  const left = rect.left + (rect.width - tooltip.offsetWidth) / 2;
  tooltip.style.left = `${Math.max(8, Math.min(left, innerWidth - tooltip.offsetWidth - 8))}px`;
  const above = rect.top - tooltip.offsetHeight - 6;
  tooltip.style.top = `${above >= 8 ? above : rect.bottom + 6}px`;
}

document.addEventListener('keydown', event => {
  if (event.key === 'Escape') hideStats();
});
window.addEventListener('scroll', hideStats, true);
window.addEventListener('resize', hideStats);

function meter(cell, value) {
  if (!Number.isFinite(value)) {
    if (activeCell === cell) hideStats();
    cell.removeAttribute('tabindex');
    cell.textContent = '–';
    return;
  }
  cell.tabIndex = 0;
  const level = Math.max(0, Math.min(100, Math.round(value)));
  const bar = cell.firstElementChild || document.createElement('span');
  if (bar.textContent === `${level}%`) return;
  bar.className = 'meter';
  bar.textContent = `${level}%`;
  bar.style.setProperty('--level', `${level}%`);
  bar.style.setProperty('--fill', level >= 90 ? '#ce4248' : level >= 75 ? '#cc800d' : '#0a9d80');
  if (!bar.parentNode) cell.replaceChildren(bar);
}

function addRow(index) {
  const row = rows.insertRow();
  for (let i = 0; i < table.tHead.rows[0].cells.length; i++) row.insertCell();
  for (let i = 8; i <= 10; i++) {
    const cell = row.cells[i];
    cell.onmouseenter = cell.onfocus = () => showStats(cell);
    cell.onmouseleave = cell.onblur = () => {
      if (activeCell === cell) hideStats();
    };
  }
  const detail = rows.insertRow();
  detail.className = 'detail';
  detail.id = `detail-${index}`;
  detail.hidden = true;
  detail.insertCell().colSpan = row.cells.length;
  const button = document.createElement('button');
  button.setAttribute('aria-controls', detail.id);
  button.setAttribute('aria-expanded', 'false');
  button.onclick = () => {
    detail.hidden = !detail.hidden;
    button.setAttribute('aria-expanded', String(!detail.hidden));
    if (!detail.hidden) showDetails(row, row.server);
  };
  row.cells[1].append(button);
  return row;
}

function updateRow(server, index) {
  const row = rows.rows[index * 2] || addRow(index);
  const detail = row.nextElementSibling;
  const cells = row.cells;
  const button = cells[1].firstChild;
  if (button.textContent !== server.name) {
    button.textContent = server.name;
    detail.hidden = true;
    button.setAttribute('aria-expanded', 'false');
  }
  const online = server.online4 || server.online6;
  cells[0].textContent = online ? '執行中' : '維護中';
  cells[0].className = online ? 'online' : 'offline';
  cells[2].textContent = server.type;
  cells[3].textContent = server.location;
  row.server = server;
  if (online) {
    cells[4].textContent = server.uptime;
    cells[5].textContent = server.load.toFixed(2);
    cells[6].textContent = `${bytes(server.network_rx)}/s / ${bytes(server.network_tx)}/s`;
    cells[7].textContent = `${bytes(server.network_in)} / ${bytes(server.network_out)}`;
    meter(cells[8], server.cpu);
    meter(cells[9], 100 * server.memory_used / server.memory_total);
    meter(cells[10], 100 * server.hdd_used / server.hdd_total);
  } else {
    for (let i = 4; i < 8; i++) cells[i].textContent = '–';
    for (let i = 8; i <= 10; i++) meter(cells[i], null);
  }
  if (!detail.hidden) showDetails(row, server);
}

function showDetails(row, server) {
  const cells = row.cells;
  const detail = row.nextElementSibling;
  const details = [`類型：${server.type}`, `位置：${server.location}`,
    `IPv4：${server.online4 ? '在線' : '離線'}`, `IPv6：${server.online6 ? '在線' : '離線'}`];
  if (server.online4 || server.online6) {
    details.push(`上線時間：${server.uptime}`, `負載：${cells[5].textContent}`,
      `網速 ↓ / ↑：${cells[6].textContent}`, `流量 ↓ / ↑：${cells[7].textContent}`,
      `記憶體：${bytes(server.memory_used * 1024)} / ${bytes(server.memory_total * 1024)}`,
      `交換空間：${bytes(server.swap_used * 1024)} / ${bytes(server.swap_total * 1024)}`,
      `硬碟：${bytes(server.hdd_used * 1048576)} / ${bytes(server.hdd_total * 1048576)}`);
    if (server.custom) details.push(server.custom);
  }
  detail.cells[0].replaceChildren(...details.map(text => {
    const item = document.createElement('span');
    item.textContent = text;
    return item;
  }));
}

async function refresh() {
  try {
    const response = await fetch('json/stats.json', {cache: 'no-store', signal: AbortSignal.timeout(10000)});
    if (!response.ok) throw new Error(response.status);
    const data = await response.json();
    const time = new Date(Number(data.updated) * 1000);
    const servers = data.servers;
    servers.forEach(updateRow);
    while (rows.rows.length > servers.length * 2) rows.deleteRow(-1);
    table.hidden = !servers.length;
    if (activeCell) {
      if (activeCell.isConnected) showStats(activeCell);
      else hideStats();
    }
    const online = servers.filter(s => s.online4 || s.online6).length;
    count.textContent = `在線 ${online} / ${servers.length} 個節點`;
    updated.textContent = `最後更新 ${time.toLocaleTimeString('zh-TW', {hour12: false})}`;
    const stale = Date.now() - time.getTime() > 15000;
    message.classList.toggle('error', stale);
    message.textContent = stale ? '資料已超過 15 秒未更新' : servers.length ? '' : '尚無節點';
  } catch {
    message.className = 'error';
    message.textContent = '無法取得最新狀態，正在重新連線…';
  } finally {
    setTimeout(refresh, 1500);
  }
}

refresh();
