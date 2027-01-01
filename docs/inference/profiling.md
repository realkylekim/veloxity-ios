# Veloxity 端側推理量測

## 在實機錄製

從專案根目錄執行 `Scripts/inference/profile_device.py`。預設附加到已在指定 iPhone 執行的 `Veloxity` 程序，不會安裝、啟動或切換 App。先在 Xcode 完成裝置配對，啟用開發者模式，以可剖析的 Release 組態啟動 App。使用不含私人對話的測試資料。追蹤檔可能含裝置識別碼、程式路徑、記憶體和系統事件，應留在本機。

```sh
python3 Scripts/inference/profile_device.py list
```

用清單中的 UDID 或唯一且完全相符的名稱指定手機。將 `PHONE` 設為該值，`MODEL_SHA256` 設為實際權重摘要。工具核對 `xcdevice` 與 `xctrace` 的線上狀態，排除模擬器、主機和其他裝置。名稱重複時改用 UDID。清單能證明主機安裝了哪些工具，能否在該硬體錄到對應資料仍須實錄核實。

```sh
RESULTS="$(mktemp -d "${TMPDIR:-/tmp}/veloxity-profile.XXXXXX")"
python3 Scripts/inference/profile_device.py record --dry-run --device "$PHONE" \
  --profile power --duration 15m --out "$RESULTS/preview"
python3 Scripts/inference/profile_device.py record --device "$PHONE" \
  --profile power --duration 15m --variant before --scenario sustained \
  --model-sha256 "$MODEL_SHA256" --out "$RESULTS/before-power"
```

`--dry-run` 可預覽離線手機的指令及設定，不建立目錄。實錄時每次指定一個全新的輸出目錄。等待 Instruments 顯示開始錄製後，執行固定工作負載。錄製時限只控制採樣視窗，不會替 App 送出問題或延長生成。15、30 分鐘持續測試如需記錄前後閒置，請將錄製視窗設為 17、32 分鐘，分別保留至少一分鐘。基準與重構版使用相同的初始熱狀態、環境、電量、亮度、網路、畫面、Companion 品質、模型、權重、精度、上下文、提示、取樣與輸出條件。輪替先後順序，區分冷啟動、暖權重和暖會話，至少重複三組。

要單獨分析 [裝置探針](../../Scripts/inference/device/Probe.swift)，明確傳入 `--target VXProbe`。此模式使用 `xythera.veloxity.runtimeprobe26` 的 signpost。探針啟動就會開始測試，附加追蹤可能錯過載入及較早的測項。只比較完整覆蓋的區間，且將探針與 Veloxity App 的數據分開。若需完整冷啟動，改從 Instruments 指定已安裝的探針，啟動並錄製。

每個成功錄製的目錄包括 `run.trace`、`options.json`、`toc.xml` 及 `manifest.json`。若有 Allocations 統計，還會匯出 `allocations.xml`。手動填入的模型摘要屬實驗標籤，需與 App 的驗證紀錄比對。提早結束、裝置或程序不符時，腳本會留下 `incomplete` 狀態。狀態為 `recorded-needs-inspection` 代表已錄製，仍須檢查各軌道覆蓋、事件遺失、工作負載與輸出一致性。

## 各項實驗分開錄製

| `--profile` | 建議用途 | 驗收時注意 |
|---|---|---|
| `power` | 長時間功耗、熱狀態與結束後閒置 | 無線配對並拔除有線與無線充電，固定亮度 |
| `cpu`、`system` | CPU 熱點、排程、鎖與等待 | 對照 signpost 和相依採樣，辨識 CPU 等 GPU 的時段 |
| `metal`、`counters` | Metal command buffer、kernel、資源與效能計數器 | 確認硬體支援，檢查有無實際樣本、計數器範圍及單位 |
| `coreml` | 模型載入、特化與 prediction 的運算位置 | 分開觀察 prefill、decode 和形狀切換，核對未支援的算子與搬移成本 |
| `allocations`、`vm`、`leaks` | 物件配置、虛擬記憶體區域及洩漏 | 先錄短段，再重複取消、切換及釋放。VM Tracker 每 5 秒取快照，可能漏掉瞬時尖峰 |

詳細追蹤本身會改變記憶體和執行時間。請分別錄製各項，每組另留沒有掛載 Instruments 的對照。用相同實驗條件覆蓋短提示、長輸出、長上下文、20 輪、編輯／分支、Thinking、工具、RAG、圖像、Companion 與 Voice。同一台手機上的網路、背景工作和螢幕內容都會改變讀數。

```sh
python3 Scripts/inference/profile_device.py record --device "$PHONE" --duration 60s \
  --profile counters --scenario prefill-decode --variant after --out "$RESULTS/after-counters"
python3 Scripts/inference/profile_device.py inspect "$RESULTS/after-counters/run.trace"
python3 Scripts/inference/profile_device.py inspect "$RESULTS/after-counters/run.trace" \
  --schema OSSignpostIntervals --export "$RESULTS/intervals.xml"
```

先用 `inspect` 查該次 trace 的 `schemas`。只有存在的 schema 可供匯出，部分資料只能在 Instruments 裡檢視。以 `org.xythera.veloxity` 和 `Inference` 篩選 signpost，定位 Request、ModelLoad、CoreMLLoad、Tokenization、Prefix、Prefill、Decode、Sampling、Verification、Rollback、Streaming 和 Release。CPU 區間可能只包含送出工作，GPU 仍在非同步執行。對照 Metal 與 Core ML 軌道和相依採樣，避免將重疊的階段直接相加。

### 能源、頻寬和運算位置的證據

- [Apple Power Profiler 文件](https://developer.apple.com/documentation/xcode/measuring-your-app-s-power-use-with-power-profiler) 和 [WWDC25 示範](https://developer.apple.com/videos/play/wwdc2025/226/) 說明 iOS 26 起的量測。整機值是每小時使用的電池能量比例，充電時可能顯示 0。App 的 power impact 是相對指標，不能直接換算為瓦數或焦耳。Xcode 配對會影響休眠，長時間閒置另用手機上的 Performance Trace 驗證。
- 只在有同一時基且經校準的功率或能量樣本時，才對完整請求積分，報告焦耳／請求、焦耳／實際輸出 token、平均瓦數、量測範圍與誤差。另列 Thinking 和工具 token，排除未接受猜測、重播與人工插入的邊界。若扣除同期閒置，分開列出原值及校正值。無資料維持 `null`。系統熱狀態無法提供攝氏度。
- 依 [Apple Metal 效能指南](https://developer.apple.com/documentation/xcode/analyzing-the-performance-of-your-metal-app) 檢查計數器是否啟用。若目標支援但沒有樣本，改在 Instruments 的 Game Performance 錄製選項選取可用的 counter set。只有涵蓋 DRAM 的實測讀寫位元組才能計算對應範圍的 bytes/token。快取、映射檔大小、GPU 配置量和理論權重大小都不能替代 DRAM 計數。當伴隨工作負載同時執行，應標明整機或 GPU 範圍。
- [MLComputePlan](https://developer.apple.com/documentation/coreml/mlcomputeplan-85vdw) 描述預計的裝置選擇。[Xcode 的 Core ML 效能報告](https://developer.apple.com/documentation/coreml/analyzing-a-core-ml-model-s-performance-in-xcode) 可補充逐算子的裝置紀錄。Requested、Planned、Observed 分欄記錄。若實際 App 的 trace 未揭示執行位置，Observed 維持未驗證，不能把 `.cpuAndNeuralEngine` 當成 ANE 使用率。
- [Apple 的電池分析指南](https://developer.apple.com/documentation/xcode/analyzing-your-app-s-battery-use) 說明 MetricKit 可供觀察較長期間的趨勢。單次請求的功耗需要時間對齊的測量。

## 可重現的主機文字微測試

```sh
swiftc -O -whole-module-optimization -g Intelligence/Runtime/TokenStream.swift \
  Scripts/inference/stream_benchmark.swift -o "$RESULTS/parser"
"$RESULTS/parser" 7
for side in before after; do
  xcrun xctrace record --template Allocations --output "$RESULTS/$side.trace" \
    --launch -- "$RESULTS/parser" "--$side"
  python3 Scripts/inference/profile_device.py inspect "$RESULTS/$side.trace"
done
swiftc -O -whole-module-optimization -enable-bare-slash-regex Core/Localization/Localization.swift \
  Rendering/Markdown/MessageMarkdown.swift Rendering/Markdown/MarkdownPlans.swift \
  Rendering/Markdown/MarkdownSource.swift Scripts/inference/stream_markdown_benchmark.swift \
  -o "$RESULTS/markdown"
"$RESULTS/markdown" 7
```

MacBook Pro、macOS 27.3、Xcode 27.2、Swift 6.4.2。解析測試使用固定中英文、表情符號、思考標記與停止序列，每四個片段取一次快照。基準實作重現修改前工作區的文字解碼和控制標記清理，兩方皆排除模型、`llama_token_to_piece` 和畫面繪製。程式比對完整結果與累計快照位元組，另以單元測試驗證跨位元組界線及工具隱私。七次執行的中位數如下。

| 測項 | 原先 | 重構後 |
|---|---:|---:|
| 256 個片段 | 3.949 ms | 0.030 ms |
| 1,024 個片段 | 56.775 ms | 0.116 ms |
| 2,048 個片段 | 220.083 ms | 0.226 ms |
| 4,887 位元組 Markdown，102 次重繪準備 | 1,702.253 ms | 75.241 ms |

Markdown 測試使用含粗體和斜體的雙語段落，逐次比對全部 AttributedString 屬性。可重用的段落限單次串流，超過 128 KiB、程式碼、區塊語法、公式與引用等情況改走原解析器。最後完整繪製仍沿用原路徑。此數據不含 UIKit 排版及顯示。

另以 Xcode Allocations 各錄一次，每種長度 12 次請求，共 36 次。All Heap Allocations 由 118,041 降至 6,775，降低 94.26%。累計配置位元組由 296,022,960 降至 1,088,928。此數值包含程序啟動與測試資料，並非記憶體峰值。初版通用 Sequence 在未開啟全模組最佳化時曾造成額外小額配置，後來改用連續原始緩衝區，以上結果採專案 Release 使用的全模組最佳化。這些實驗不能推論 iPhone 的端到端配置量、功耗或速度。

## 從獨立裝置探針啟動錄製

已安裝 [VXProbe](../../Scripts/inference/device/README.md) 並準備好模型時，可用下列命令從第一輪開始。指定其他目標會拒絕啟動。採用顯示名稱 VX Probe 或執行檔名 VXProbe 核實目標。程序被 Instruments 停止前需留出足夠完成時間，實際結果以容器內狀態及四輪摘要為準。

```sh
python3 Scripts/inference/profile_device.py record --device "$PHONE" --target VXProbe \
  --launch-probe cow --tokens 32 --profile power --duration 18s \
  --model-sha256 "$MODEL_SHA256" --out "$RESULTS/cow"
python3 Scripts/inference/trace_intervals.py "$RESULTS/cow/run.trace"
```

`--launch-probe` 可選 baseline、cow、backend 或其正反三組順序。熱狀態、trace 及是否充電需獨立核對。比較短測時將主機驗證的 SHA-256 填入匯出結果的 reportedModelSHA256 欄位，再執行 compare_device.py。解碼範圍包含主機與後端等待。從相對 Impact 不推算瓦或焦耳。
