# ServerStatus

正體中文 | [English](README.en.md)

ServerStatus 集中顯示多臺 Linux 主機的連線狀態、上線時間、負載、網路流量、CPU、記憶體與硬碟用量。每臺受監控的主機執行一個用戶端，向伺服器端回報資料。

![ServerStatus 狀態頁，顯示節點連線狀態、負載、網路流量與資源用量](images/dashboard.jpg)

| 元件 | 預設版本 | 可選版本 | systemd 服務 |
| --- | --- | --- | --- |
| 伺服器端 | C++ | Rust | `status-server.service` |
| 用戶端 | Python 3 | Rust | `status-client.service` |

兩端可以獨立選擇版本，四種組合皆可互通。Rust 用戶端不需要 Python。

## 安裝

在使用 systemd 的 Linux 主機上下載安裝腳本。腳本支援 Debian、Ubuntu、CentOS 和 Arch Linux 的套件管理工具。請先安裝 `wget`。

```bash
wget https://raw.githubusercontent.com/CunFeng-Walton/ServerStatus/master/status.sh
sudo bash status.sh s  # 伺服器端選單
sudo bash status.sh c  # 用戶端選單
```

1. 在伺服器端選單輸入 `1` 安裝。接著按 Enter 使用 C++，或輸入 `2` 選擇 Rust。
2. 指定接收監控資料的 TCP 連接埠，預設為 `35601`，範圍為 `1024` 至 `65535`。這不是瀏覽器使用的 HTTP 連接埠。
3. 選擇由腳本設定 Caddy，或自行將網站根目錄設為 `/usr/local/ServerStatus/web`。
4. 再次執行 `sudo bash status.sh s`，選擇 `7` 修改預設帳號與密碼，並為每臺主機建立獨立的節點帳號。
5. 在每臺受監控的主機執行 `sudo bash status.sh c`，輸入 `1` 安裝。按 Enter 使用 Python 3，或輸入 `2` 選擇 Rust。填入伺服器位址、TCP 連接埠及對應的節點帳密。

Rust 版使用 GitHub 原始碼壓縮檔中的 `Cargo.lock` 在本機編譯。需要 Rust 1.75 以上、Cargo、C 連結器、unzip、jq，以及連線至 crates.io 的能力。若發行版提供的工具鏈過舊，請先安裝符合版本要求的工具鏈。

Linux 用戶端從 `/proc/net/dev` 讀取網路介面計數器，回報即時網速及開機以來的累計流量。

## 安全與權限

- 兩種版本皆使用原有的明文 TCP 通訊協定。請透過受信任的內網或 VPN 傳輸，並限制哪些主機能連線至監控連接埠。網站啟用 HTTPS 不會加密用戶端的回報連線。
- 安裝與管理需要 root，兩個服務均以 `www-data:www-data` 執行。相同帳號下的其他程式也能讀取監控憑證，請勿與不受信任的網站共用帳號。
- 伺服器端需要寫入 `web/json`。不要將整個網站或程式目錄設為可寫，也不要將 `server/` 或 `client/` 放在網站根目錄下。

## 設定與管理

以下路徑均相對於 `/usr/local/ServerStatus/`。

| 路徑 | 用途 |
| --- | --- |
| `server/config.json` | 兩種伺服器端共用的節點帳號、密碼、名稱、位置與停用狀態 |
| `server/config.conf` | 伺服器端監聽連接埠，例如 `PORT=35601` |
| `client/status-client.py` | Python 用戶端程式及連線設定 |
| `client/config.json` | Rust 用戶端連線設定 |
| `web/json/stats.json` | 伺服器端自動產生的公開狀態資料 |

Rust 用戶端設定範例，請替換範例密碼：

```json
{
  "server": "127.0.0.1",
  "port": 35601,
  "username": "s01",
  "password": "password"
}
```

兩端選單皆可使用 `2` 更新、`3` 解除安裝、`4` 啟動、`5` 停止、`6` 重新啟動、`7` 修改設定、`8` 檢視資訊、`9` 查看紀錄。更新會沿用已安裝的版本，並非切換版本。解除安裝前請先備份設定與自訂網頁；伺服器端的解除安裝流程也會移除 Caddy，若其他網站共用 Caddy，請勿直接使用此選項。

手動修改設定後，重新啟動對應服務。以下以伺服器端為例，用戶端請將 `status-server` 換成 `status-client`：

```bash
sudo systemctl restart status-server
systemctl status status-server
sudo journalctl -fu status-server
```

## 從 init.d 或舊版 systemd 遷移

先備份設定。若原本使用低於 `1024` 的監聽連接埠，請先修改 `server/config.conf`，並同步更新用戶端。從本倉庫根目錄執行對應指令：

```bash
sudo bash status.sh s migrate  # 伺服器端
sudo bash status.sh c migrate  # 用戶端
```

遷移使用本機 `service/` 內的服務定義，停止舊服務、移除舊啟動項，設定權限後啟用並啟動新服務。此操作不會將原版程式改為 Rust。

## 網頁

`web/` 不需要打包。狀態表每 1.5 秒讀取一次 `json/stats.json`。將滑鼠移至節點名稱可查看 IPv4 和 IPv6 的連線狀態，移至流量可查看收發總和。CPU、記憶體和硬碟也有詳細統計，記憶體另列交換空間。也可按 Tab 鍵查看，按 Esc 關閉提示。

負載低於 0.5 顯示綠色，0.5 至 1 顯示藍色。負載超過 1，或 CPU、記憶體、交換空間、硬碟任一使用率達 75%，執行狀態轉黃。IPv4 和 IPv6 都離線時顯示紅色「維護中」。

下載與上傳各有一條網速色條。以 KiB/s 計，100 以下為綠色，超過 100 但未達 1,024 為藍色，達 1,024 轉黃，達 10,240 轉紅。

修改網頁邏輯時，請編輯 `web/status.ts`，再從倉庫根目錄執行 `npx --yes --package=typescript@5.9.3 tsc -p web`，一併提交產生的 `web/status.js`。安裝主機不需要 Node.js。

更新伺服器端時，預設保留現有網頁。若要同時更新網頁，請在提示時輸入 `y`。若只要更新網頁，請先備份自訂檔案，再從倉庫根目錄執行：

```bash
sudo install -m 0644 web/{index.html,favicon.ico,status.css,status.js} /usr/local/ServerStatus/web/
```

這不會覆蓋 `web/json`，也不需要重新啟動服務。

## 手動編譯與安裝

從倉庫根目錄編譯所需的程式：

```bash
# Rust，可加上 --bin status-server 或 --bin status-client 只編譯其中一端
cargo build --release --locked --manifest-path rust/Cargo.toml

# C++，需要 make、gcc 和 g++
make -C server
```

以下為全新安裝範例，不要用來覆蓋現有設定。每臺主機只需執行對應段落，並選擇一種實作。

### 伺服器端

```bash
base=/usr/local/ServerStatus
sudo install -d -m 0755 "$base/server" "$base/web"
# Rust；若使用 C++，請改執行下一行註解中的指令
sudo install -m 0755 rust/target/release/status-server "$base/server/"
# sudo install -m 0755 server/sergate "$base/server/"
sudo install -m 0600 server/config.json "$base/server/config.json"
sudoedit "$base/server/config.json"
sudo install -m 0644 web/{index.html,favicon.ico,status.css,status.js} "$base/web/"
sudo bash status.sh s migrate
```

### 用戶端

```bash
base=/usr/local/ServerStatus/client
sudo install -d -m 0750 "$base"
# Rust：使用上方 JSON 範例建立設定檔
sudo install -m 0755 rust/target/release/status-client "$base/"
sudo install -m 0600 /dev/null "$base/config.json"
sudoedit "$base/config.json"
# Python 3：以以下兩行取代上方三行 Rust 安裝指令
# sudo install -m 0600 clients/status-client.py "$base/"
# sudoedit "$base/status-client.py"
sudo bash status.sh c migrate
```

其他平臺可安裝 `psutil`，修改 `clients/status-psutil.py` 的連線設定後使用 Python 執行。

## 相關專案與授權

本專案延續 [ServerStatus-Hotaru](https://github.com/CokeMine/ServerStatus-Hotaru)、[ServerStatus-Toyo](https://github.com/ToyoDAdoubiBackup/ServerStatus-Toyo) 與 [BotoX/ServerStatus](https://github.com/BotoX/ServerStatus) 的工作。授權條款見 [LICENSE](LICENSE)。

安裝與管理工具使用 [jq](https://github.com/jqlang/jq) 和 [i18n-iso-countries](https://github.com/michaelwittig/node-i18n-iso-countries) 的地區代碼資料。可選用 [Caddy](https://caddyserver.com/) 提供網站服務。
