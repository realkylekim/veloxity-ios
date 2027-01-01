# Veloxity 本機推理與能耗驗證

2026-12-26，工作區版本。此次能證明減少重複預填、縮短部分多輪對話的首詞元延遲。沒有經校準的 J/token、持續瓦數、實體 DRAM 流量、機身溫度與 ANE 使用率。不能從延遲、電量百分比或 Power Impact 推算這些數字。

## 重現方式與量測邊界

[裝置探針](../../Scripts/inference/device/README.md)與正式程式共用 InferenceSession 和裝置版 llama.xcframework。測試沒有安裝或替換正式手機 App，沒有匯入私人對話。請分開解讀三個層級。

| 工作負載 | 對照 | 變更後 | 量測意義 |
|---|---:|---:|---|
| iPhone Air，4B，後三輪提交預填 | 1,020 | 195 | 減少 80.88%，每輪 65 個新詞元或必要重播 |
| 同裝置，後三輪 TTFT 中位數 | 881.56 ms | 292.29 ms | 減少 66.84%，下方反向實驗，有順序偏差 |
| 同裝置，加上後端 greedy | 292.29 ms | 289.96 ms | 128 次取樣取得選中的 ID，單次差異太小，未確認加速 |
| 模擬器，4B，後三輪提交預填 | 1,017 | 195 | 減少 80.83%，CPU 完整 App 路徑 |
| 模擬器，4B，後三輪 TTFT 中位數 | 約 3.259 s | 0.628 s | 包含 Chat Template 和取樣，非可見首字時間 |
| Mac，36 次文字解析的堆積配置次數 | 118,041 | 6,775 | 減少 94.26%，不含推理與 UIKit |
| Mac，2,048 段文字解析 | 220.083 ms | 0.226 ms | 最佳化編譯，七次中位數 |
| Mac，102 次 Markdown 準備 | 1,702.253 ms | 75.241 ms | 限可重用段落，逐次核對屬性 |
| Mac，同一答案內重複檢索 20 次 | 5,456 ms | 268 ms | 500 次向量請求中重用 474 次，非首次檢索 |

**實機設定。** iPhone Air，A19 Pro，iOS 27.3.1。Qwen3.5 hybrid，4,326,350,848 個參數，2,783,449,152 位元組 GGUF。主機核對的 SHA-256 為 `1f4fc7260a536f3fbbb9bf23fe85f6fe7e544b7a858bedb6fc7f7000e7622b81`。共用同一檔案與載入的權重。完整 Metal offload 請求、FP16 KV、4,096 context、256 batch 和 microbatch、2 CPU threads、greedy。四輪分別輸入 226、283、340、397 個 template 後的詞元。每輪測量首 32 個詞元，含可能尚未顯示的推理內容。這個長度只屬於對照工作負載。TTFT 從每輪開始計到第一次抽樣，排除權重及 context 首次建立，包含同步預填。固定歷史不把這 32 個截取詞元回填。相同輪次的原始輸入與輸出詞元摘要均一致，不能由此推斷完整回答的品質。

**實驗順序。** 第一輪依序執行 baseline、cow、backend，TTFT 中位數約為 0.871、0.401、0.347 秒。系統由 nominal 經 fair 進入 serious，末輪速度降至約 10.15 token/s。反向實驗從 nominal 開始，依序跑 backend、cow、baseline，最後一輪轉 fair，後三輪速率中位數各 20.29、19.22、15.95 token/s。順序會改變速率排名，不能宣稱持續吞吐量提升。第一輪及重構前模擬器原始暫存檔在主機清理後不再可用，此處只保留當時讀到的摘要。可重新檢查[反向實機逐輪紀錄](../verification/inference/runtime/iPhoneAir-reverse.json)與[完整 App 模擬器紀錄](../verification/inference/runtime/simulator.txt)。對照組使用相同權重與一個 context，透過原先單序列的 hybrid 回退限制重現重算，未在實機部署歷史版 App。

```sh
python3 Scripts/inference/compare_device.py docs/verification/inference/runtime/iPhoneAir-reverse.json
python3 Scripts/inference/llama/audit.py
python3 -B -m unittest discover -s Scripts/inference/tuning -v
```

**App 路徑。** [InferenceRuntimeTests](../../Tests/ChatTests/InferenceRuntimeTests.swift) 透過 LocalEngine 提交合成對話。VXPAIR 各欄依序為模型摘要前綴、輪次、引擎、上下文、提示數、重用數、生成數、TTFT 秒、預填秒、解碼速率、抽樣峰值位元組、起訖熱狀態、可見文字摘要前綴。4B 啟用 Thinking，輸出預算 160，每輪 126 個生成詞元，可見回答摘要前綴均為 635241ac823ee4a8。初版 TTFT 依序約 2.089、2.754、3.259、3.692 秒，新版對應保留樣本為 3.765、0.613、0.628、0.647 秒。冷啟動沒有改善保證，首輪會受頁面快取與驗證影響，抽樣 footprint 從約 2.99 增至 3.07 GB。另測 135M 二十輪，既有版本對普通 Transformer 已能重用，變更後 13,275 個輸入重用 11,277 個。這不是 4B 的二十輪結果。

## 執行流程與限制

1. [HybridRuntime](../../Intelligence/Runtime/HybridRuntime.swift) 的 chat、Dot 及多步工具路徑在本機模型分支進入 [LocalEngine](../../Intelligence/Runtime/LocalEngine.swift)。原工作區已有 resident 權重、一個有時限的 kept context、LCP、可選加密磁碟快取與依 batch 分批。單序列的 hybrid 在需要撤銷先前生成尾段時無法任意裁切 recurrent state，實測每輪重算。沒有把歷史 GitHub 檢查的固定 256 或每次釋放誤當現況。
2. [Session](../../Intelligence/Runtime/InferenceSession.swift) 以完整模板後的 Int32 序列建立雙葉壓縮前綴樹。一個模型與主 context、一個有界替代分支，原生 sequence copy 可分享注意力槽，recurrent 狀態另佔空間。每次至少重播最後一個輸入位置以取得 logits。hybrid 在提示結尾前八個詞元存精確狀態，只有逐詞元符合才能用，八是可調整的保守邊界，並非模板固定長度。SWA 核對現存範圍，不進行不支援的分支與推測。重用不安全、用量不足或截斷失敗時清空重算。未以丟棄歷史或預設 KV 降精度換取收益。
3. 所有權包含對話、Dot 身分與可用的帳號範圍。Temporary、語音、圖片及實驗不保留聊天 session。刪除、鎖定、變更、匯入、登出、切換帳號、記憶體壓力及 150 秒閒置會使狀態失效。工具分類借用序列 0，清除分類結果後從序列 1 恢復原對話。若無空間安全保留，完整重算。時間移到本機系統指令末段，保留系統優先權。時間、記憶或 RAG 真的改變前綴時仍須重算其後資料。圖片未以純文字 ID 假裝命中。
4. [串流與量測](profiling.md)包含增量 UTF-8、終止與控制標記、Thinking、工具、文字差異及 Markdown 快取。完整快照仍服務舊的更新介面，複雜區塊及完成時完整渲染。沒有加上詞元延遲。安全中止、系統記憶體預算和原有的產品輸出設定仍有效。CPU 工作有原生 abort 回呼，已提交 Metal 工作和單次 Core ML prediction 可能需完成後才能退出。OSSignposter 的 decode 時間可能只涵蓋提交，後續 sampling 包含相依的 GPU 等待，正式聊天不逐詞元添加同步。
5. [GGUF 與 Metal 稽核](../architecture/LlamaBackend.md)及[連結報告](../verification/inference/runtime/abi.json)記錄現有融合、排程、Metal 特化與升級風險。原本未綁定 sampler 時完整 logits 由主機存取。相容時直接註冊 sampler，末端僅在已有 sampled tensor 才移除其餘輸出。自動只對 Metal greedy 啟用，進階取樣可明確選擇。grammar、DRY、Mirostat、額外檢查以及多列驗證等使用安全路徑。後端回傳 ID 不能證明每個算子在 GPU，也不保證減少等量 DRAM 流量。
6. 免額外權重的推測解碼可在 Studio 開啟。從三詞元索引尋找符合的較長序列，批次驗證單一路徑，保留 bonus row。草稿為確定的 d，依序只抽一次目標 p，命中率為 p(d)，不命中條件下取得的詞元本身就服從 p(x)/(1−p(d))，x ≠ d。未接受的列不進 sampler，無須撤銷 RNG、grammar 或懲罰狀態。失敗撤銷 KV，回退花費與接受率過差便停止推測。不同批量可能改變浮點捨入。這不適用一般機率草稿 q。4B 模擬器其中一次提出 47、接受 30、驗證 16 批、回退 9 次，普通、推測及同會話再生成均得到相同可見文字和 126 個詞元。自適應提前退出會改變計數，尚未證明 4B 裝置功耗收益。
7. [Core ML 工具鏈與數值結果](../../Scripts/inference/coreml/README.md)涵蓋原始權重、詞表、合併順序、模板、位置與因果遮罩、分組查詢、分批推理、MLState 和壓縮實驗。實際完成 SmolLM2-135M，非 Qwen3.5 4B。需保留經驗證的 GGUF 檔作為詞表與模板來源，只載入 vocabulary，不在 Core ML 前向計算時讓 GGUF 權重同時常駐。獨立下載需有有效 HTTPS 端點與可信的 manifest 摘要；成功下載端點未驗證。Mac CPU 與 .all 各自比對五組 12 詞元貪婪生成均為 60/60，另測 8,192 個位置。要求 CPU+ANE 時 MLComputePlan 全部 1,832 個已規劃算子偏好 CPU，不能據此宣稱 ANE 有實際使用量。
8. [協調器](../../Intelligence/Runtime/InferenceCoordinator.swift)使用可取消 FIFO、常駐重用、能力檢查與工作負載登記。[離線設定檔](../../Scripts/inference/tuning/README.md)以配對、校準過的資料做 Pareto 篩選，熱狀態、裝置、版本、模型、上下文、分批或同時工作不符合即停用。Hybrid 僅能在符合實測條件的獨立 Companion 或動作負載中選後端，沒有匯入合格數據時回到原生路徑；尚無合格的實機能耗設定檔。[檢索](../inference-retrieval.md)另有單次回答的查詢快取與受權限約束的增量向量索引。

## 實機剖析與技術取捨

[Power Profiler 數值摘錄](../verification/inference/runtime/iPhoneAir-power.json)為獨立 cow 組。19.865 秒 trace 包含四輪完整標記，預填 555.65、282.27、285.06、292.17 ms，解碼約 1.65、1.64、1.64、1.79 秒。裝置全程 fair。GPU Impact 在推理中有 51–57 的相對讀數，最後解碼結束後的完整 bins 回到 0。這只說明該程序的 GPU 工作停止，不能代表整機零耗電。CPU、顯示與 GPU 的分桶時間不同。SystemPowerLevel 為 0.0%/hr，Metal 系統功率軌沒有樣本。不以此換算電池能量。原始 trace 保留在本機，不提交識別碼、完整呼叫堆疊或使用者資料。

* [WWDC26 機器學習指南](https://developer.apple.com/wwdc26/guides/machine-learning/)新增 Core AI、Metal 4 與 MLX 的記憶體及矩陣運算選項。[BaseRT](https://arxiv.org/abs/2607.19438) 把 M5 的矩陣路徑優先用於 prefill。這與單詞元頻寬瓶頸的調校方向不同。M5 的成績不能搬到 A19 Pro。GPU Neural Accelerator 與獨立 ANE 也要分開記錄。未將 Foundation Models 當作自訂推理後端。
* [Apple 的 Core ML Llama](https://machinelearning.apple.com/research/core-ml-on-device-llama)、[WWDC24](https://developer.apple.com/videos/play/wwdc2024/10161/) 和 [MLComputePlan](https://developer.apple.com/documentation/coreml/analyzing-a-core-ml-model-s-performance-in-xcode) 是本次可變形狀、模型內 KV 及裝置規劃的依據。[實測 ANE 放置的研究](https://arxiv.org/abs/2608.22110) 顯示權重編碼也會改變分區。保留 FP16 主圖，拆開 int4、int8、LUT、混合精度和稀疏化數值報告。未因硬體名稱擅自搬移圖或啟用量化。
* [MLX Swift ChatSession](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/ChatSession.swift) 與 [KVCache](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXLMCommon/KVCache.swift) 提供串行狀態和可裁切性的對照。[SGLang 的 RadixAttention](https://arxiv.org/abs/2312.07104) 與 [PagedAttention](https://arxiv.org/abs/2309.06180) 說明共用相同前綴和分塊配置。這裡用有限分支及 llama memory API，保留 Extended Memory 既有的分頁路徑。沒有在原生 Metal 層重寫完整分頁式注意力。SSM 的 hidden state 和回繞後的 SWA 不能套用一般 K/V 截尾假設。
* [精確推測取樣](https://arxiv.org/abs/2211.17192) 需要驗證分布並在拒絕時正確補樣。只實作上述確定性候選的特例。 [Apple ReDrafter](https://machinelearning.apple.com/research/recurrent-drafter)、[Speculative Streaming](https://machinelearning.apple.com/research/llm-inference)、[EAGLE-3](https://arxiv.org/abs/2503.01840) 與 [Medusa](https://arxiv.org/abs/2401.10774) 需要訓練過的輔助頭、可用隱藏層或模型修改。現有 GGUF 與 135M Core ML 套件無法互為 4B 的同詞表草稿。未實作一般 draft model、跨後端同步、MTP 或多候選樹驗證。
* [行動 NPU 能效研究](https://arxiv.org/abs/2607.05475)、[AHASD](https://arxiv.org/abs/2604.25326) 和[持續負載測試](https://arxiv.org/abs/2603.23640) 強調運算階段差別、排程及長時間測量。沒有足以抵消 KV 和權重轉移的實測資料。未開啟 ANE prefill 與 Metal decode 互換、跨後端模型切片、LLM 連續批次排程或專用 ANE reranker。現有評測工具以實測資料篩選，未對 kernel、layout、shape 或多項參數執行完整 Bayesian、TPE 和 Hyperband 搜尋。
* 原版與本版都沒有可校準的實機 J/token。以 4B 密集模型純 4 位元權重、每個詞元完整遍歷一次為例，4×10⁹×4/8×20 約 40 GB/s。此例省略量化表、分層、權重共用、KV 與快取，不能當作本機 DRAM 計量。此工作未替換正式 XCFramework 或加入未驗證的自訂 Metal kernels。沒有完成 15/30 分鐘持續測試、長輸出、多模態、Companion 與語音同跑的配對功耗驗收。首輪已進入 serious，長測工具另有安全中止，未規避裝置熱保護。

## iPhone 上的自訂 Core ML 驗收

使用上述裝置及同一份轉換後的 SmolLM2-135M-Instruct FP16 套件。隔離探針直接編譯正式 CoreMLDecoder 和 MemoryGovernor，載入預先核對的 16 個輸入 ID，實際執行 MLState 預填、11 次增量前向、回退到第 8 個位置和重播。各組獨立啟動，順序為 CPU＋ANE、自動、CPU、CPU＋GPU。全部 12 個詞元與參考逐一相同，回退重播首列 logits 的最大絕對差異均為 0。測試條件只涵蓋這個已知答案。完整 App 的模板、詞表和切換另有模擬器測試。

| 實機請求與數據 | 規劃偏好 | 計畫分析 | 模型載入 | 載入後首詞元 | 後續 11 次中位數 |
|---|---|---:|---:|---:|---:|
| [CPU＋ANE](../verification/inference/runtime/iPhoneAir-ane.json) | [CPU 1,832](../verification/inference/runtime/iPhoneAir-ane-plan.json) | 4.129 s | 2.039 s | 91.5 ms | 27.47 ms |
| [自動](../verification/inference/runtime/iPhoneAir-all.json) | [GPU 1,830，CPU 2](../verification/inference/runtime/iPhoneAir-all-plan.json) | 4.917 s | 2.314 s | 3,223.7 ms | 27.65 ms |
| [CPU](../verification/inference/runtime/iPhoneAir-cpu.json) | [CPU 1,832](../verification/inference/runtime/iPhoneAir-cpu-plan.json) | 1.665 s | 0.647 s | 71.5 ms | 22.53 ms |
| [CPU＋GPU](../verification/inference/runtime/iPhoneAir-gpu.json) | [GPU 1,831，CPU 1](../verification/inference/runtime/iPhoneAir-gpu-plan.json) | 2.885 s | 1.902 s | 145.3 ms | 26.64 ms |

各組另有 1,774 個缺少配置資訊的常數。首組編譯 0.434 s，後三組命中編譯快取。計畫分析由探針明確要求，普通對話不執行這一步。首個形狀特化、權重映射和快取可干擾首詞元，一次實驗無法比較長期效能。結果只支持公開 API 的規劃偏好，觀測落點仍為 unverified，沒有為任何組別推定 ANE 使用率。未把這個較小模型替換成 4B 對照組。

## 長測中止紀錄

[實機 15 分鐘測試的中止紀錄](../verification/inference/runtime/iPhoneAir-interrupted.json) 使用 `--minutes 15 --turns 20 --tokens 160 --variants backend`。裝置已進行其他實驗，起始為 fair，並非冷機。載入後 14.971 秒，iOS 回報 serious，探針依安全規則退出。第一輪完成 160 個詞元，約 13.04 token/s，第二輪生成至第 12 個詞元。不能用這個時間推算一般聊天多久會過熱。沒有強行繼續或緊接著做 30 分鐘壓力測試。手機測試容器及其模型已移除。

實機對照能支持高重用的短請求改善，長輸出時每個目標模型前向仍需要讀取大量權重。現有證據不能回答每個詞元是否省下 25–40% 能量、持續平均功耗是否下降 20%、生成速度是否能長時間維持，以及整個 App 的配置是否減少 80%。這些均未通過驗收。

## 工作區驗證

* Xcode 27.2，Veloxity Debug 在 generic iOS 裝置目標以 CODE_SIGNING_ALLOWED=NO 完成編譯，另在 iPhone Air 模擬器建置及執行測試。實機執行的是簽署的隔離探針，正式 App 未安裝到手機。
* [最後一次模擬器執行](../verification/inference/runtime/simulator-final.txt)共 73 項，通過 72 項，缺少系統英文 NLContextualEmbedding 資源跳過 1 項。包含 4B、20 輪 135M、Core ML 匯入與切換、取消、工具分類後回復、取樣及語法、原生 KV 與加密前綴、Qwen2.5 Q8_0 和小型 MoE 數值對照、檢索與串流。最終版 4B 後三輪 TTFT 中位數 0.653 秒。原始改動對照表採另一輪相同條件樣本，均提交 195 個提示詞元。
* 重現測試需使用隔離環境，預先在 Model Hub 安裝測試程式指定摘要的兩個 GGUF，將轉換後套件放到測試 App 的 Library/Caches/runtime-smoke.vxcoreml。額外的 [Qwen2.5 Q8_0](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/blob/main/qwen2.5-0.5b-instruct-q8_0.gguf) 放入模擬器 tmp/qwen-stream.gguf，並用 [make_moe_fixture.py](../../Scripts/inference/make_moe_fixture.py) 產生 tmp/qwen3moe-fixture.gguf。兩者均會由測試核對摘要。完整模型不提交到版本庫。
* 10 項能效工具測試通過，覆蓋配對、冷暖條件、熱狀態、儀表積分、信賴門檻和退化拒絕。腳本不替實測資料背書。專案結構與既有 13 語系檢查通過。
* [推理設定介面測試](../../Tests/ChatUITests/TuningLabUITests.swift)在 iPhone Air 模擬器額外通過 1 項。從本機模型庫選取已安裝的 SmolLM2，進入 Studio，開啟推理引擎設定後返回。[畫面](../verification/inference/runtime/inference-settings.png)可見先前請求的 Core ML CPU 與缺少套件時回到 GGUF 的提示。後端實際切換由前述整合測試驗證。

[Metal 診斷組的推理輸出](../verification/inference/runtime/iPhoneAir-metal.json) 與反向測試的四組輸出摘要相符。Metal System Trace 加 GPU Counters 在 17 秒後達到錄製上限，Xcode 記錄了索引遺失，匯出停滯超過五分鐘，無法取得可驗證的完整 trace。上述數據來自探針本身。不能據此聲稱已量到 kernel dispatch、記憶體控制器頻寬、CPU/GPU 等待時間、暫存器溢出或 occupancy。
