# VXProbe 實機推理測試

VXProbe 是獨立的 iPhone 測試 App，識別碼為 `xythera.veloxity.runtimeprobe26`。它直接編譯正式專案的 [InferenceSession.swift](../../../Intelligence/Runtime/InferenceSession.swift)、[CoreMLDecoder.swift](../../../Intelligence/Runtime/CoreMLDecoder.swift) 及 MemoryGovernor，連結專案內的 llama.xcframework。量測範圍限於以下合成文字負載，完整 App 的串流、Thinking、工具、多模態與 Companion 需另測。

## 建置及準備

從專案根目錄執行，輸出到新的暫存目錄。第一個執行檔只在 Mac 驗證參數、時長邊界及停止條件。建置腳本產出最佳化的 arm64 iPhone App 及 dSYM，沒有簽署、安裝或裝置操作。

```sh
out="$(mktemp -d "${TMPDIR:-/tmp}/vxprobe.XXXXXX")"
xcrun swiftc -parse-as-library Scripts/inference/device/ProbePlan.swift \
  Scripts/inference/device/PlanChecks.swift -o "$out/planchecks"
"$out/planchecks"
bash Scripts/inference/device/build.sh "$out"
```

在有權使用的開發裝置上，使用符合該識別碼的開發描述檔與簽署身分，先簽署內嵌 framework，再簽署並安裝測試 App。正式 Veloxity 的容器與設定不參與測試。先用 `--check` 啟動，讀取測試 App 容器下 `Documents/results.json` 的可用儲存與記憶體資訊。確認裝置空間充足後，將同一份具聊天模板的 GGUF 放入測試 App 容器的 `Documents/model.gguf`。在 Mac 以 `shasum -a 256` 記錄權重的檔案摘要及來源，避免在手機計時前完整掃描權重。App 的 `modelBytes` 只記錄檔案長度，不能單獨驗證權重相同。

## Core ML 獨立驗收

以[轉換工具](../coreml/README.md)產生並驗證 SmolLM2-135M-Instruct 套件，將目錄放在測試 App 的 `Documents/smol.vxcoreml`，確認目錄下一層為 `manifest.json` 與 `Decoder.mlpackage`。此模式直接使用 [Smoke.swift](../coreml/Smoke.swift) 的 16 個提示詞元，無須傳入原始 GGUF。套件需配對該測試使用的 GGUF SHA-256 `2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d`。

每次只用一組參數啟動，例如 `--coreml ane` 請求 CPU 和 Neural Engine，`--coreml all` 請求所有可用裝置。另支援 `cpu` 和 `gpu`，後者允許 CPU 和 GPU。每次先匯出 `Documents/results.json` 和 `Documents/plan.json`，下次啟動會替換結果。運算位置的 `plannedCounts` 來自 MLComputePlan 的首選裝置，`?` 表示未知，`observedPlacement` 仍待 Instruments 驗證。

測試只執行一次 prefill、11 次獨立 decode 和一次從位置 8 重播。12 個 greedy 詞元須符合參考序列，重播首個詞元須相同，且 logits 最大絕對差須小於 1。這是小模型正確性檢查，4B 效能須另測。每個階段及預測間檢查中斷條件，進入 serious 或 critical 時停止。檢查 `status`、`failureStage` 及 `stage`，未正常結束的紀錄只供除錯。

`compiledCacheHit` 表示編譯前是否已有編譯快取。時間以秒為單位，`ttft` 從 prefill 開始計算到第一個詞元，`startupToFirstTokenSeconds` 另計安裝、編譯、運算計畫檢查、載入和記錄時間。`tokenSeconds` 對應後續 11 個詞元的個別預測與取樣，`samples` 為各階段和各詞元的系統開機時間、熱狀態及記憶體快照。

## GGUF 啟動參數

每次測試重新啟動程序，在啟動時提供以下參數。App 進入前景會立即開始，測試期間會保持螢幕開啟。先匯出每一次的結果，下次啟動會替換 `results.json`，含 `--check`。

| 參數組合 | 工作負載 |
|---|---|
| `--check` | 只讀取裝置資訊，無須權重 |
| 無 | 依序執行 baseline、cow、backend，各 4 輪，每輪最多 32 個輸出 token |
| `--variants backend,cow,baseline --turns 20 --tokens 160` | 依指定順序各跑一段 20 輪對話 |
| `--variants baseline --minutes 15 --turns 20 --tokens 160` | 15 分鐘基準負載 |
| `--variants backend --minutes 15 --turns 20 --tokens 160` | 使用相同條件比較 backend |
| `--variants cow --minutes 30 --turns 20 --tokens 160` | 30 分鐘 cow 負載，另以相同參數替換為 baseline 或 backend 對照 |

`--turns` 接受 1 至 20，`--tokens` 接受 1 至 512。這些參數只控制合成工作負載。模型遇到 EOG 即結束該輪。超過上下文的輸入會回報錯誤，保持原始提示不裁切。長測試限定 `--minutes 15` 或 `--minutes 30`，每次一組配置，省略配置時用 backend。載入權重及建立首個 context 後以單調時鐘開始，重複跑相同的對話。每輪之間沒有刻意等待。每個對話週期結束後清空 KV 與 session，沿用同一個 context、batch 和模型。達到目標時完成當前輪才結束，因此應採用實際的 `elapsedSeconds`。

點畫面上的「停止測試」、App 進入背景、收到記憶體警告、取得非零且低於 256 MiB 的可用記憶體或進入 critical 熱狀態均會停止測試。長測試另於 serious 停止。檢查點涵蓋載入進度回呼、每批 prefill、取樣及 decode。已送出的原生工作可能需完成同步才會釋放。無法保證系統終止或暫停程序前有時間完成最後一次寫入。

## 比較內容

所有組別使用 GGUF 原生聊天模板、固定前文、相同的英語複製要求與歷史答案。後續提示固定，以便取樣分歧時仍能比較相同輸入。設定為 4096 context、256 batch 與 microbatch、2 個 CPU 執行緒、FP16 KV、greedy、Flash Attention auto 和 999 層 GPU offload 請求。實際算子位置需以 Metal trace 確認。

* baseline 每組建立一個單序列 context，每批 prefill 保留末列 logits。沿用正式 session 的安全前綴復用邏輯，對可回滾的架構仍可能命中。此組無混合模型第二序列檢查點。
* cow 啟用統一 KV、第二序列及架構適用的檢查點，僅在最後一批提示輸出 logits。和 baseline 相比，這同時改變檢查點與中間 logits，不能把整體差值全歸給其中一項。
* backend 在 cow 基礎上再註冊後端 greedy 取樣鏈，有已選 token 時移除其餘輸出。以 `backendSelected` 核實選中 token 的回傳次數，計數可能包含 EOG。這個值無法證明 GPU 使用率或匯流排實際傳輸量。

## 保存與判讀

`Documents/results.json` 每完成一輪會原子替換。短測試每次包含所有 `rows`。長測試進行時先追加一行至 `journal` 指定的 `Documents/turns-<UUID>.jsonl`，再更新小型摘要，結束或可處理的中斷才一次寫入全部 `rows`。若程序被系統終止，保留兩個檔案，僅使用完整且序號連續的紀錄。每組測試都應記錄裝置、OS、建置、模型摘要、亮度、供電、初始熱狀態及執行順序。

* 只有 `status == "finished"` 且輪數或持續時間足夠時，才算完整測試。中止時查閱 `failure`、`interruptedTurn` 及 `thermalTimeline`。部分輪不納入 `completedTokens`。熱狀態為系統列舉值，0、1、2、3 依序為 nominal、fair、serious、critical。
* `sequence` 為全程序號，`cycle`、`turn` 從 0 開始。依同週期與同輪對齊 `promptSHA256`、`sha256`、輸出數及 EOG 行為。摘要是以 arm64 上的 Int32 token 原始位元組計算。長測試可完成的輪數會隨速度變動，將配對比較與整段吞吐量分開列示。
* `ttft` 自每輪開始至首次抽樣，`prefill` 包含前綴復用與同步，`elapsed` 涵蓋該輪工作至末次同步及提交。單位為秒。`contextSetup` 是每組一次的成本，在該組每列重複記載。`speed` 衡量首次至末次非 EOG token 間的速率。長測試的端到端吞吐量採 `completedTokens / elapsedSeconds`，包括週期重設及紀錄成本。
* `reused` 與 `prompt` 為該輪 token 數，實算 prefill 數為兩者之差。`sampledPeak` 是已採樣的 process physical footprint 最大值，可能漏掉短暫峰值。`startUptime`、`workloadUptime` 及 `thermalTimeline` 使用系統開機時鐘。
* 另依[實機量測指南](../../../docs/inference/profiling.md)錄製同一工作負載，指定 `--target VXProbe`，對齊 `Prefill`、`Decode` signpost。缺少已校準功率樣本或 DRAM 計數器時，焦耳、瓦數及 DRAM bytes/token 均維持未驗證。輪替配置順序，在相似起始條件下重複測量。

取回所有資料後可移除獨立的 VXProbe 及其測試容器。保留原始模型與正式 Veloxity 資料。
