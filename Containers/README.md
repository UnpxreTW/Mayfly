# Linux 容器映像

`mayfly spawn --os linux` 起的是容器，容器裡有什麼由映像決定。這個目錄放的是給 CI job 用的三顆映像的定義與建置流程。

內建別名 `alpine` 只夠冒煙：它沒有 `/bin/bash`，跑不了 job runner 的步驟腳本。

## 三顆映像

| 目錄 | 用途 | 內容 |
|---|---|---|
| `ci-lint` | 只做靜態檢查的 job | Debian bookworm-slim ＋ git／curl／jq ＋ SwiftLint、SwiftFormat 的 arm64 執行檔（無 Swift toolchain） |
| `ci-swift` | 在 Linux 上 `swift build` / `swift test` 的 job | 官方 `swift:6.3.3-bookworm` ＋ git／curl／jq |
| `ci-lua` | Lua 專案（Lua 5.1 方言）的靜態檢查與測試 job | Debian bookworm-slim ＋ git／curl／jq ＋ StyLua、selene 的 arm64 執行檔、Lua 5.1 與 LuaJIT 直譯器、busted（無編譯工具鏈） |

`ci-lint` 與 `ci-swift` 分成兩顆是因為兩種 job 的體積差一個量級：只跑 lint 的 job 不必為了工具鏈多拉幾 GB。`ci-lua` 給的是另一個語言的 job，跟 Swift 的兩顆不共用工具。

## 映像要滿足的條件

執行環境是容器，起來之後 job runner 會直接在裡面跑指令，所以下列每一項都是硬需求：

- `/bin/bash`（步驟腳本以登入 shell `-l` 執行）與 `/bin/sh`
- `base64`、`mkdir`、`dirname`、`chmod`、`umask`（注入檔的解碼與落檔）
- `git` 與 `ca-certificates`（取碼走 `git init` / `fetch` / `checkout`，倉庫 URL 是 HTTPS）
- `/tmp` 可寫（工作根在 `/tmp` 下）
- `/bin/true`、`/bin/sleep`（就緒探測與保活）
- `HOME` 有值（`bash -l` 與 git 都會讀）
- `linux/arm64`、執行身分 root

這幾項在 `.github/workflows/containers.yml` 的冒煙步驟裡逐條驗，改 Dockerfile 時不必自己記。

## 建置與發佈

建置與推送都由 `Container images` workflow 做，跑在 arm64 runner 上：

- **pull request**：只建置與冒煙，不推。
- **main** 或 **手動觸發**（`workflow_dispatch`）：建置、冒煙，然後推上 `ghcr.io/unpxretw/mayfly-ci-lint`、`ghcr.io/unpxretw/mayfly-ci-swift` 與 `ghcr.io/unpxretw/mayfly-ci-lua`，標 `latest` 與該次 commit 的 SHA。

推完那一次的 job summary 會印出 digest 形的完整參照：

```
ghcr.io/unpxretw/mayfly-ci-lint@sha256:...
```

部署時要引用的是這個 digest，不是 `latest`——`latest` 會被下一次推蓋掉，同一組設定在不同時間點會拉到不同的東西。

本機要單獨建一顆時（需要能建 `linux/arm64` 的 container runtime）：

```shell
docker build --platform linux/arm64 -t mayfly-ci-lint Containers/ci-lint
```

## 把 digest 註冊成別名

`mayfly spawn <別名> --os linux` 只收別名，別名要指到哪顆映像由 golden root 下的 `linux-images.json` 決定（golden root＝`MAYFLY_GOLDEN_ROOT`，沒設就是 `~/.mayfly/golden`）：

```json
{
  "version": 1,
  "images": {
    "ci-lint": {
      "reference": "ghcr.io/unpxretw/mayfly-ci-lint@sha256:...",
      "rootfsGiB": 4
    },
    "ci-swift": {
      "reference": "ghcr.io/unpxretw/mayfly-ci-swift@sha256:...",
      "rootfsGiB": 16
    }
  }
}
```

| 欄 | 說明 |
|---|---|
| `version` | 目前只收 `1` |
| 別名 | 只能是 `[A-Za-z0-9][A-Za-z0-9._-]*`——含 `/` 或 `:` 的字串會被當成完整的 OCI 參照直接使用，寫成別名永遠不會生效，所以改檔當下就會被擋 |
| `reference` | 貼上一節印出來的 digest 形參照 |
| `rootfsGiB` | 省略就用內建預設（1 GiB）。`ci-lint` 與 `ci-swift` 的體積差一個量級，大小是逐別名的事，不是一個全域值調得動的 |

daemon 啟動時讀這份檔，日誌會印出讀到的路徑與條目數；檔案不在就只用內建別名（`alpine`，冒煙用）。**檔案在但解不開時 daemon 會拒絕啟動**——那份檔是寫給這台機器的意圖，解不開卻照樣起來，`spawn` 會拿內建別名回一個看起來成功的結果，錯誤要到 job 在錯的映像裡跑失敗才浮出來。

改完檔要重啟 daemon 才生效。第一次用新別名 spawn 會當場拉映像（還沒有 kernel 快取時另加一次 kernel 下載，初次約十幾分鐘），這段沒有逾時、呼叫端會一直等——換 digest 之後先手動 spawn 一次暖快取，再讓 job 進來。

## 在本機燒映像

沒有 registry、也不想經過上面的 workflow 時，可以在跑 daemon 的那台機器上直接燒一顆：從 base 映像起一台容器、跑一支設定腳本，把結果固化成新映像並寫進 `linux-images.json`。

```shell
mayfly linux bake linux-6.3.3 --base ci-swift --provision provision.sh --verify verify.sh
```

| 選項 | 說明 |
|---|---|
| `<別名>` | 寫進別名表的別名，規則同上一節。別名表已有同名別名時要加 `--replace`；只差大小寫的別名一律擋下（兩者會對到同一個映像名） |
| `--base` | 起設定容器用的映像：別名或完整參照。容器接網路，設定腳本可以裝套件 |
| `--provision` | 設定腳本，以 root、`bash -l` 在容器裡執行；非 0 結束就整次作廢 |
| `--verify` | 選用。新映像起來、通過內建冒煙之後，在同一台容器裡多跑的驗證腳本 |
| `--rootfs-gib` | 設定容器、冒煙容器與新別名共用的 rootfs 大小；省略就沿用 base 別名的大小 |
| `--cpus`、`--memory-gib` | 設定容器與冒煙容器的 vCPU 數與記憶體（GiB），預設各 4 |
| `--readiness-timeout` | 每台容器等就緒的上限（秒），預設 180 |
| `--replace` | 別名已存在時覆寫 |

燒的步驟：

1. 照 base 起容器、跑設定腳本，輸出即時轉到 stderr。
2. 用容器裡的 GNU tar 把整個 rootfs 匯出成一層（`/run`、`/tmp`、`/var/tmp` 只留空目錄，`/etc/resolv.conf` 不進映像；`/proc`、`/sys`、`/dev` 連目錄都不進，容器啟動掛載時會自動建立）。base 是 Alpine 這類用 busybox tar 的映像時，設定腳本要先裝 GNU tar。
3. 封成單層映像，載入本機 image store，參照是 `mayfly.local/<小寫別名>:b<UTC 時刻>`。這個網域解析不到，萬一本機的映像不見了也不會從外面拉到同名的別人的映像。
4. 以新映像起一台容器，逐條驗上面〈映像要滿足的條件〉（`HOME` 那一條改驗 `/etc/passwd` 裡 root 的家目錄有值：這一步的命令不帶映像設定的環境變數）；有 `--verify` 就接著跑它。任一項不過，新映像從 image store 移除、不寫別名表。
5. 寫進別名表。成功時 stdout 印新映像的參照。

使用時注意：

- 燒的時候讓 daemon 停著，燒完再啟動它才會讀到新別名。image store 的參照表沒有跨行程的鎖，兩邊同時寫可能互相蓋掉；兩個行程各開一顆容器網路能否並存也還沒驗過。
- 這支命令自己開容器，執行檔要帶虛擬化的 entitlement（`Scripts/build-signed-cli.sh` 建出的那一支）。
- 不設逾時。要中途停下就送 SIGINT 或 SIGTERM：當下那台容器整台停掉、暫存檔收掉，不寫別名表。
- 映像只有一層、未壓縮，佔的空間約等於 rootfs 的實際大小。同一個別名每燒一次多一顆映像（舊參照仍可用），不用的要自己清。

## 更新工具版本

SwiftLint 與 SwiftFormat 的版本與 sha256 釘在 `Containers/ci-lint/Dockerfile` 的 `ARG` 裡。要升版就改那四行：版本號自己填，checksum 取下載回來的 zip 自己算（release 沒有附 checksum 檔）。

```shell
curl -fsSL -o /tmp/swiftlint.zip https://github.com/realm/SwiftLint/releases/download/<版本>/swiftlint_linux_arm64.zip
shasum -a 256 /tmp/swiftlint.zip
```

只釘版本號釘不住內容——release 資產可以被重新上傳，所以 checksum 是必要的，不是裝飾。

`ci-lua` 的版本都釘在 `Containers/ci-lua/Dockerfile` 裡，升版時版本號與 sha256 一起改：

- StyLua：`ARG` 兩行，checksum 取法同上（下載 `stylua-linux-aarch64.zip` 自己算）。
- selene：`ARG` 兩行。它的 Linux release 資產只有 x86-64，所以改從 crates.io 的發佈套件（`https://static.crates.io/crates/selene/selene-<版本>.crate`）在 Rust 映像裡建，checksum 算的是這個 `.crate` 檔；Rust 映像的版本在該階段的 `FROM` 那行。
- busted 與它的整串相依：每個 rock 的檔名、網址、checksum 寫在下載那一步，安裝順序寫在下一步。升 busted 時先看新版 rockspec 的 `dependencies`，相依有增減或要升版的，兩步一起改。
- Lua 5.1 與 LuaJIT：Debian 套件，跟著 base 映像走，不另外釘版本。

Swift toolchain 版本在 `Containers/ci-swift/Dockerfile` 的 `FROM` 那行，跟著 macOS guest 的版本走：兩邊不同版時，同一份 package 在兩軌的結果差異會分不清是平台差異還是版本差異。
