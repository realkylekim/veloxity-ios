<p align="center"><img src="docs/images/header.jpg" alt="五個柔軟的 3D 角色 Dot：戴貝雷帽的藍色、戴眼鏡的黃色、白色、戴墨鏡的粉紅色和綠色" width="100%"></p>

<h1 align="center">Veloxity for iOS</h1>

<p align="center">
  <b>屬於你的 AI：任選模型、內建真正的 Linux 電腦，記憶留在你的裝置上。</b><br>
  以原生 Swift 打造，支援 iPhone、iPad 與 Apple Watch。
</p>

<p align="center">
  <a href="LICENSE"><img alt="授權：GPL v3" src="https://img.shields.io/badge/授權-GPL--3.0-E2673B"></a>
  <img alt="平台：iOS 27" src="https://img.shields.io/badge/iOS-27-1f1f1f">
  <img alt="Swift 5 語言模式" src="https://img.shields.io/badge/Swift-5-F05138">
  <img alt="13 種語言" src="https://img.shields.io/badge/語言-13-3F6FE0">
</p>

<p align="center"><a href="README.md">English</a> · <b>繁體中文</b></p>

<table>
  <tr>
    <td width="25%"><img src="docs/images/chat.jpg" alt="對話：替安靜的圖書館取名字"></td>
    <td width="25%"><img src="docs/images/dots.jpg" alt="兩個 Dot 組成的群組，一個寫作、一個查核"></td>
    <td width="25%"><img src="docs/images/research.jpg" alt="附有編號引用的研究報告"></td>
    <td width="25%"><img src="docs/images/tasks.jpg" alt="可立即、單次、重複或依事件執行的任務"></td>
  </tr>
</table>

## 能做什麼

### 想用哪個模型都可以

裝置上的模型、自己的伺服器，或你付費的服務都能用，對話中途也能切換。內建 OpenAI、Anthropic、Gemini、Bedrock、Cohere、Cloudflare、Replicate、Hugging Face 與 Ollama 的原生介接，其他相容 OpenAI 協定的服務也能接上。請求直接從你的裝置送到供應商，金鑰存放在鑰匙圈。你可以替每種工作指定模型、設定預算，或讓幾個模型互相檢查。

### App 裡的一台電腦

<table>
  <tr>
    <td width="33%"><img src="docs/images/linux.jpg" alt="Linux 程式在各自的視窗中執行，下方有 Dock"></td>
    <td width="33%"><img src="docs/images/providers.jpg" alt="供應商頁面，Dot 的每個部分都能指定模型"></td>
    <td width="33%"><img src="docs/images/shield.jpg" alt="隱私護盾把私人資料換成虛構資料"></td>
  </tr>
</table>

Dot OS 是直接在 App 裡執行的小型 Linux，不需要越獄，也不需要伺服器。程式會在對話旁開啟各自的視窗。你的 Dot 可以使用終端機、編輯檔案和預覽網站，做有風險的事之前會先問你。你也可以透過 SSH、RDP 與 VNC 連接其他電腦。

### 隱私護盾

訊息送往外部模型之前，姓名、電話、地址、金鑰等私人資料會換成合理的虛構資料，回答串流回來時再即時還原。偵測過程與對照表都留在你的裝置上。

> [!IMPORTANT]
> 這是假名化，不是匿名化。在 13 種語言、650 句的盲測中，自動模式有 30% 的姓名、公司與地址沒有完全遮住，其中公司名稱最弱，達 64%。重要內容請先用預覽確認實際送出的文字。[測量方式](Scripts/ShieldNames/README.md)

### 還有這些

- **Dot** 是有角色、個性、日誌與記憶的助理，記憶可以查看也可以刪除，還能組成群組一起工作。
- **StarMesh** 不靠網際網路，就能在附近裝置之間傳遞加密訊息。[Station](Station/README.md) 韌體可以把 ESP32 開發板變成中繼站。
- **鍵盤** 提供聽寫、寫作協助與多語言的裝置端預測，包括注音、倉頡與拼音。
- **語音** 的聆聽與朗讀都能在裝置上完成。
- **Companion** 是以 Metal 繪製的 3D 角色，角色模型和專屬聲音不包含在這個專案庫裡。
- 另有可開啟來源的**研究**、**學習**、排程任務、技能與健康紀錄。

## 自行建置

需要 Apple 晶片的 Mac、Xcode 27，以及約 15 GB 可用空間。

```sh
git clone --depth 1 https://github.com/realkylekim/veloxity-ios.git
cd veloxity-ios
open Veloxity.xcodeproj
```

選擇 **Veloxity** scheme 和模擬器後執行。要裝到實機，請在 Signing & Capabilities 選擇自己的團隊，並更改 Bundle ID 與 App Group。

**專案庫不含模型。** 語音、景深與動作模型會在第一次用到時下載，每個部分都會核對 SHA-256，詳見[模型下載](docs/companion/ModelDownloads.md)。

**不一定需要 Veloxity 帳號。** 在「設定 → Intelligence → 供應商」加入供應商，或下載本機模型，就能開始對話。Debug 版本會尋找 `localhost:3003` 上的 Veloxity 伺服器；在 scheme 設定 `VELOXITY_PRODUCTION=true` 可改用公開伺服器。

Linux 引擎、Tor 與推論函式庫已編譯好，放在 `Vendor/`。Linux 部分的原始碼、修補檔與建置腳本在 [ComputerCore](ComputerCore)。

## 專案結構

| 資料夾 | 內容 |
| --- | --- |
| `App` | 啟動、視窗與導覽 |
| `Features` | 每個功能一個資料夾：Chat、Dots、StarMesh、Companion、Health、Vault 等 |
| `Intelligence` | 供應商與路由、隱私護盾、代理、記憶、本機模型 |
| `ComputerCore` | Linux 引擎、Dot OS，以及 SSH 與遠端桌面 |
| `Keyboard` | 鍵盤延伸功能與語言引擎 |
| `Core` | 網路、儲存、加密與在地化 |
| `DesignSystem`、`Rendering`、`Audio` | 介面元件、Metal 與 Markdown、語音 |
| `Station` | ESP32 韌體與安裝工具 |

更多細節請看[架構說明](docs/architecture/README.md)與 [DESIGN.md](DESIGN.md)。

## 目前狀態

Veloxity 仍在積極開發，大多數功能只在模擬器測試過，尚未在實機完整驗證。供應商介接是以本機模擬伺服器測試，沒有用過真實金鑰。Station 韌體可以為五種 ESP32 晶片編譯，但還沒在開發板上試過。Linux 引擎以直譯方式執行 x86 程式，沒有 JIT，因此大型程式會比較慢。

## 參與

歡迎提出 Issue 與 Pull Request。請先閱讀 [AGENTS.md](AGENTS.md)，介面文字一律放進 String Catalog，送出前執行檢查：

```sh
python3 Scripts/l10n/validate_localization.py
```

## 授權

Veloxity for iOS 是自由軟體，採用 [GNU 通用公共授權條款第 3 版](LICENSE)。他人製作的部分保留各自的授權，列於 [THIRD_PARTY.md](THIRD_PARTY.md)。本授權不涵蓋其他公司的商標與標誌。

Dot OS 建立在 [iSH](https://github.com/ish-app/ish) 與 [Alpine Linux](https://alpinelinux.org) 之上。感謝每一位作品出現在這裡的人。
