# Mayfly

全 Swift、Apple Silicon、**ephemeral-first** 的 macOS / Linux VM 工具，建在 Apple Virtualization.framework 上。

> ⚠️ 狀態：Early WIP — 早期開發階段，暫不建議使用。

## 需求

macOS 26+（Apple Silicon）、Xcode 26+。建置 app 另需 Tuist，版本釘在 `.config/mise.toml`。

## guest 管理者密碼

guest 裡要用 `sudo` 的步驟（裝系統憑證、改系統設定）需要 guest 管理者的密碼。`mayfly secret` 把它存在本機使用者的 keychain、需要時餵給命令，不必放在腳本旁的明文檔：

```shell
mayfly secret set <別名>                 # 終端機上無回顯輸入兩次
mayfly secret set <別名> < <密碼檔>      # 或從既有的檔案匯入一次（之後即可刪掉該檔）
mayfly secret feed <別名> -- ssh admin@<guest IP> sudo -S <命令…>
mayfly secret rm <別名>
```

- 密碼不收命令列參數；`feed` 把密碼加一個換行寫進命令的 stdin 後關閉，命令的輸出與結束碼原樣傳出。
- 存放處是 generic password 項目（service 為 `Mayfly guest admin password`、account 為別名），一律經 `/usr/bin/security` 讀寫，`mayfly` 重建、重簽後照樣讀得到。`--keychain <絕對路徑>` 可改用另一個已存在的 keychain 檔。
- keychain 的解鎖狀態綁在登入工作階段上：經 ssh 登入的每一條連線都是新的工作階段。keychain 鎖著時 `mayfly secret` 回報錯誤（等授權最多 30 秒、不會一直卡住），請在**同一個 shell** 裡先 `security unlock-keychain`、再接著跑 `mayfly secret`。

## 烤製 macOS golden

新的 golden 從既有的 golden 分階段烤出來，每一步都能停下來看結果、失敗就地修了再接著做：

```shell
mayfly clone <base golden> <工作複本>      # 準備：CoW 複本
mayfly run <工作複本>                       # 開機：印 READY ip=…，前景駐留到 guest 停止（可重複開關機）
ssh admin@<guest IP> …                      # 執行：自己 ssh／scp；要 sudo 時用 mayfly secret feed，最後在 guest 內關機
mayfly golden seal <工作複本> <別名> [--recipe <步驟檔>]… [--replace]
mayfly destroy <工作複本>                   # 放棄：不封存就刪掉（daemon 沒在跑時，引數當路徑）
```

- `seal` 把工作複本改名進 golden root（`MAYFLY_GOLDEN_ROOT`，未設時為狀態目錄下的 `golden`）成為 `<別名>.bundle`（取代既有別名時沿用原位置），清掉可拋標記，並在 bundle 內寫 `provenance.json`：base 的路徑、封存時間、執行封存的 `mayfly` 與各 `--recipe` 檔的 SHA256。成功時 stdout 印新 golden 的路徑。
- 工作複本必須和 golden root 在同一卷。別名已存在時要帶 `--replace`，舊的 bundle 會被刪掉。任一步失敗時工作複本留在原位、仍可 `destroy`。
- guest 有沒有乾淨關機 `seal` 判斷不了，關機由呼叫端負責；`mayfly run` 或 daemon 還開著這份複本時 `seal` 會拒絕。
- daemon 每次 spawn 都重新解析別名，新別名不必重啟 daemon 就能用；`--replace` 進行中，正要從同一別名 spawn 的請求可能失敗。
- 撤回沒做完時（例如原位被別的東西佔了）`seal` 回報留在原地的位置：在 golden root 內、仍標可拋的那份是工作複本，搬回或 `destroy`；`.<別名>.replaced-…` 是被取代的舊 golden，改回原名；在原位的工作複本表示只有 `provenance.json` 沒還原成原本的內容（原本沒有這個檔時刪掉即可）。

## 開發

引擎、CLI 與畫面層都在 SwiftPM package 裡，各自建置與測試：

```shell
swift build --package-path Packages/MachineKit
swift build --package-path Packages/NymphKit
swift build --package-path Packages/mayfly-cli
swift build --package-path Packages/LinuxNodeKit
swift build --package-path Packages/MayflyUI
swift test --package-path Packages/MachineKit
swift test --package-path Packages/NymphKit
swift test --package-path Packages/mayfly-cli
swift test --package-path Packages/LinuxNodeKit
swift test --package-path Packages/MayflyUI
```

CI（GitHub Actions）跑上述指令，見 `.github/workflows/build.yml` 與 `test.yml`。

### 執行檔簽章

`mayfly` 要真的開起 guest 需要 `com.apple.security.virtualization`，而 SwiftPM 不簽 entitlement——**每一次重建都會把執行檔洗回沒有 entitlement 的 ad-hoc 簽章**，而且要等到開機器時才失敗。要在本機實跑時，用把建置與補簽綁在一起的腳本：

```shell
bash Scripts/build-signed-cli.sh
```

腳本建置 release 版後依 `Mayfly.entitlements` 重簽，並回讀確認 entitlement 真的在（讀不到就回非零）。單純跑 `swift build` 出來的執行檔沒有這一項，開 guest 會被擋下。

### app

app 需要真正的 `.app` bundle 才簽得上 `com.apple.security.virtualization`，SwiftPM 產不出來，故 app target 由 Tuist 產生（版本釘在 `.config/mise.toml`）：

```shell
tuist generate --no-open
xcodebuild -workspace Mayfly.xcworkspace -scheme Mayfly -configuration Debug -skipPackagePluginValidation build
```

`-skipPackagePluginValidation` 是非互動建置的必要旗標——package 的建置外掛在互動 Xcode 裡要人工信任，命令列不加會直接失敗。產物走 ad-hoc 簽章，不需開發者憑證。

只有 app target 進 Tuist；`mayfly` 執行檔維持純 SwiftPM。畫面程式碼放 `Packages/MayflyUI`（吃得到 lint 與單元測試），Xcode target 側只留 `Sources/MayflyApp.swift` 一個進入點。

app 的最低系統版本與四個 package 同為 macOS 26——全專案單一下限，沒有分層。

**本節的兩條指令不在 CI 覆蓋範圍**（CI 只跑上一節的 `swift build` / `swift test`）：改動 `Project.swift`、`Mayfly.entitlements` 或 `Sources/MayflyApp.swift` 後，送出前請在本機跑過 generate ＋ build。
