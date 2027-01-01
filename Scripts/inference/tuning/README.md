# 以實測資料建立 EnergyProfile

本工具離線比較同一實體 iPhone 上的 Veloxity 後端，輸出可由 Model Hub 推理設定匯入的 JSON。只選擇後端。模型、KV 精度、取樣、Thinking、有效上下文和輸出條件都固定。一般聊天不執行校準。

使用 Python 3.10 以上版本，從專案根目錄執行。

```sh
python3 -B -m unittest discover -s Scripts/inference/tuning -v
python3 Scripts/inference/tuning/energy_profile.py study.json runs.jsonl meter.csv results
```

輸出目錄必須尚未存在。條件不合、缺少配對或儀表讀數時會拒絕輸入。資料完整但沒有合格後端時只寫入 `report.json`，回傳非零狀態。只有通過檢查才會寫入 `profile.json`。單元測試在暫存目錄內使用合成數學測例，禁止把測例當成實測結果匯入。腳本無法認證操作者、裝置或儀表，匯入前必須核對原始紀錄。

## 1. 在測量前固定 study.json

使用 UTF-8 JSON 物件。保存原始檔案，包含換行在內的 SHA-256 會綁定每次量測。後續不可刪掉不利樣本、改測試數量或用同一批資料搜尋參數再驗收。每份設定檔只涵蓋一組裝置、系統、模型、參數、初始溫度和同時工作負載。

| 欄位 | 值或取得方式 |
|---|---|
| `schema`, `target`, `physicalDevice`, `heldOut` | 依序為 `1`、`"Veloxity"`、`true`、`true`。模擬器、Mac、VXProbe 和先前搜尋階段都不適用 |
| `hardware`, `os`, `version` | 實機 LocalRun 的 `machine`、`measurement.system`、GGUF `measurement.version` 原始字串，包含 OS build 及 runtime 版本 |
| `digest`, `precision` | 已驗證 GGUF 檔的 SHA-256 和量化格式，例如 `F16`。所有摘要均為小寫 64 位十六進位 |
| `coreArtifact` | 目前安裝的 Core ML `manifest.json` 原始位元組 SHA-256，未安裝則為 `null`。跨 Core ML 比較限相同 FP16 原始權重與 FP16 KV，事先完成 logits 和品質驗證 |
| `context`, `batch`, `requestedMicrobatch`, `threads`, `gpuLayers`, `quantized` | 使用者要求的 RuntimeTuning 各欄，microbatch 自動值用 `null`，最後一欄為 `quantizeKeys`。同一後端實際執行設定必須穩定 |
| `thermalStart`, `lowPowerMode` | 開始時系統 thermalState 原始整數，限 0 或 1，以及低耗電模式布林值。升至 serious 或 critical 的比較不會通過 |
| `contention` | 排序且不重複的並行工作類別陣列，可用 `companion`、`motion`、`tts`、`asr`、`embedding`、`retrieval`。只有 LLM 時填 `[]` |
| `baseline`, `candidates` | 以要求的 GPU 層數決定原生基準，正值為 `metal`，零為 `cpu`。候選陣列可用另一原生後端及 `coreML`、`neuralEngine`、`coreMLGPU`、`coreMLCPU`。政策名稱不代表已觀察到 ANE |
| `expectedPairs` | 預先決定的配對組數。每組所有後端各跑一次，冷、暖啟動各算一組 |
| `energySource`, `calibrationSHA256`, `relativeUncertainty` | 下節的儀表格式、校準紀錄檔案的 SHA-256，以及校準所得的相對不確定度上界，如 1% 填 0.01。範圍須大於 0 且小於 1 |

一個候選至少需要六個獨立提示，每個提示都各有冷、暖一組，共至少 12 組、24 筆 LocalRun。各後端須交錯先後次序，並固定亮度、環境和其他裝置負載。只使用公開、可重現的測試語料。

## 2. 每次請求記一行 runs.jsonl

每行一個 JSON 物件，務必從實驗擷取程式保留原始 `LocalRun`。可由測試流程在一般本地推理的 `generate` 完成後，用 `JSONEncoder` 編碼回傳值的第二項。也可及時保存 LocalModel 的 `generationHistory`，其內建紀錄最多保留最近 30 次。一般聊天歷史缺少以下實驗欄位與校準資料，單靠歷史無法建立設定檔。

- `run` 為原始 LocalRun 物件，包含 `tuning` 和 `measurement`。逐一明確選擇後端，不接受 fallback。使用固定非負 seed、相同取樣與輸出條件。保留 `seconds`、`firstVisibleSeconds`、`elapsed`、`speed`、`loadSeconds`、`peakBytes`、`tokens`、`promptTokens`、`coldStart`、`thermalStart`、`thermal` 和 `truncated` 等原始欄位。
- `studySHA256` 為 study.json 原始檔摘要，`digest` 為本次實際載入的 GGUF 摘要，`lowPowerMode` 是當時的布林值。
- `sample` 是全球唯一的儀表視窗字串 ID。`pair` 是各後端共用的配對組字串 ID。`order` 是該組實際順序，從 0 開始。
- `promptDigest` 是完整聊天模板套用後、包含全部歷史及注入資料的 token ID 陣列 SHA-256。採固定 little-endian Int32 編碼，不加入重複試驗序號。所有後端須使用相同 tokenizer 和模板。`promptBytes` 是傳入 LocalEngine 的當前 prompt UTF-8 位元組數。
- `outputDigest` 是相同規則下完整輸出 token ID 序列摘要。保留已接受的生成結果，排除未接受的草稿及 KV 重播。測試流程須同步驗證輸出、工具呼叫、品質與完整功能，實際符合後才能令 `qualityPassed` 為 `true`。所有配對均要求精確摘要與 token 數相符，數值相近但輸出不同的後端須另行評估。
- 不記錄提示、答案、隱藏推理內容、裝置 UDID 或憑證。摘要仍可能揭露短文本，原始測試資料只留本機。

## 3. 取得校準的 meter.csv

每個 sample 的視窗需精確對應同一次請求的 `elapsed`，包含當次載入、prefill、生成與串流。起訖時間由擷取者對齊，腳本檢查時長誤差不超過 1%。電池百分比、耗時、Power Profiler 的相對影響、Mac 抽樣及理論頻寬都無法當成實測焦耳，詳見[實機剖析說明](../../../docs/inference/profiling.md)。

- `calibrated-joules` 使用標頭 `sample,seconds,joules`，每個 sample 一行，記錄儀表積分時間與能量。
- `calibrated-watts` 使用標頭 `sample,seconds,watts`，每個 sample 多行，時間從 0 開始遞增，最後一筆對齊請求結束。使用梯形積分，讀數間隔不得超過 100 毫秒或請求時長的 5%，取較小者。

所有比較使用同一儀表、同一物理範圍與同一計算方法。若含螢幕及其他負載，需註明整機範圍。保留原始讀數、量測時基和校準證明備查。

## 4. 讀取報告與匯入

`report.json` 包含輸入檔摘要、範圍、實際設定、各後端指標、全部資料的 Pareto 前緣與篩選後前緣。每 token 能耗為總焦耳除以生成 token 總數。持續吞吐量為排除首 token 後的總數除以解碼總時間，TTFT 用中位數，P95 使用完整請求耗時的最近秩，切換成本採冷載入的 P95。另列平均瓦數、每請求能量、可見 TTFT、最大記憶體及最高熱狀態。僅當每個後端所有請求均有實測 DRAM 位元組時，頻寬指標才參與前緣比較。

同一提示所有重跑聚為一組，冷暖皆需齊全，避免把不同 seed 或重複輪次當作獨立樣本。以候選能量上界和基準下界檢驗嚴格 5% 節省門檻。當資料足以觸發保有會話時的切換，改用更嚴格的 20% 門檻並計入載入延遲。該提示須每次都勝出才計一次勝，平手保守記失敗。採[配對符號檢定](https://www.itl.nist.gov/div898/software/dataplot/refman1/auxillar/signtest.htm)的單尾二項式機率，按預先聲明的候選數乘兩種門檻做 [Bonferroni 校正](https://www.itl.nist.gov/div898/handbook/prc/section4/prc473.htm)。設定檔的 `confidence` 為 1 減校正後 p 值，限至少 0.95。這個分數不代表真實效益成立的機率，基準欄位取所有入選比較中最低分數。

冷、暖、合併三組皆不可降低吞吐量或增加 TTFT、可見 TTFT、P95、峰值記憶體或最高熱狀態。只有符合條件且未被其他合格方案支配的後端會寫入設定檔。從模型推理設定中的 J/token 區域匯入 `profile.json`，系統採 Automatic 或 Hybrid 時才會查詢。每個 GGUF 摘要只保留一份設定檔，換裝置、系統、執行器、Core ML artifact、設定或負載時須重新量測。測試結果不能外推到其他配置或任意工作負載。
