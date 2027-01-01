# 臺灣華語合成模型的 iOS 部署評估

2026-12-16 · Veloxity / Companion

**優先驗證 Breeze2‑VITS 的行動端成本，將 BlueMagpie‑TTS V2 作為讀音與韻律控制的參考。** 本次依官方模型卡、部署文件與專案介面評估。工作區沒有這兩組權重，未在 iPhone 執行推論，兩者均未納入正式語音路由。

## Breeze2‑VITS ONNX

[聯發科研究院的模型卡][breeze]說明這是從 BreezyVoice 蒸餾的臺灣華語模型。[BreezeApp 安裝文件][android]有 Android 整合範例。查核的官方資料未列出 iOS 首音延遲、即時率、耗電或記憶體峰值。

| 評估項目 | 證據與部署判斷 |
| --- | --- |
| 下載成本 | [發行檔案][files]包含 121 MB ONNX、2.52 MB 詞典及 331 B 符號表。檔案體積無法推算峰值記憶體。 |
| 發音介面 | [符號表][tokens]將 37 個注音符號編為 7–43，五個調號編為 44–48。可重用臺灣華語斷詞與選音結果，但需另外映射 ID，並確認空白、輕聲、音訊取樣率與實際 ONNX 輸入。現有 PrimeTTS 將聲調獨立傳入，不能直接沿用其張量。 |
| 語言範圍 | 符號表未列英語音素。首輪只測純華語，中英夾雜沿用現有路由。 |
| 散布條件 | 官方權重庫未列明權重與詞典授權。取得明確的修改、商用與再散布條款前，建議不隨 App 發布。Android 範例或推論框架的授權無法替代模型授權。 |

取得可測試的[指定版本][artifact]後，核對 ONNX 的 SHA-256 為 `13c5d190f911e8ab78db460749b5216663ea0b9497d4d4a2f35800b86fa4d6cf`。再以 [ONNX Runtime 行動相容性檢查工具][checker]檢查算子與動態形狀。沿用專案 ONNX Runtime，先測 CPU 雙執行緒，再比較 Core ML 執行提供者。記錄切分成幾個子圖及回退 CPU 的成本，[官方行動部署指南][mobile]也提醒跨子圖搬移可能拖慢推論。

```sh
python -m onnxruntime.tools.check_onnx_model_mobile_usability breeze2-vits.onnx
```

## BlueMagpie‑TTS V2

依 [V2 模型卡][blue]、[標記規格][markup]與[控制教學][control]，建議把下列三種資訊分開保存，讓每個合成器只接收它支援的欄位。

| 層次 | V2 的做法 | Companion 驗證重點 |
| --- | --- | --- |
| 音素 | 斷詞、選音後，可逐字指定拼音或注音。覆寫時替換音素，並以同音字對齊凍結的 Barbet 語言模型隱狀態。 | 例如「還沒還書」固定為 `hai2` 與 `huan2`。改變情緒後仍須逐字比對讀音與聲調。 |
| 時長與停頓 | 先以 10 毫秒為單位規劃每個音素，再以 20 毫秒一幀生成。可設定片段長度、停頓和字幕時間窗。 | `[慢一點]{x1.3}` 代表長度增加 30%，整句 `rate=1.3` 則是加速。測試時分別核對排程與實際音訊邊界。 |
| 重音 | `{重}`、`{重重}` 將目標詞延長、加強響度，可與讀音同時指定。 | 保持聲調標籤不變，另記詞級重音。以盲聽和基頻走勢檢查詞義、輕聲及句尾是否失真。 |

聲學模型採 36 層因果卷積與 8 步流匹配，解碼為 16 kHz 單聲道。[官方推論文件][inference]記載，預設自我定錨會額外生成第一段。12 執行緒 CPU 合成 3.3 秒語音耗時 8.5 秒，記憶體約 6 GB。這是桌面端整句耗時。比較首音時應另測 `synth_stream` 預設的 `prior` 模式及重用已授權聲紋的 `voice` 模式。

### 分階段量化

依模型卡參數量估算，Barbet 11.2 億、聲學模型 3.91 億、時長模型 1,310 萬、解碼器 1.04 億。以下按每個參數的位元數換算十進位 GB，僅涵蓋這四個模組，未計量化尺度、聲音先驗、其他模型、中間張量與工作緩衝區。

| 實驗組 | 理想權重容量 |
| --- | ---: |
| 四者均為 FP16 | 3.26 GB |
| Barbet INT8，其餘 FP16 | 2.14 GB |
| Barbet INT4、聲學卷積 INT8，時長與解碼維持 FP16 | 1.19 GB |

先建立浮點參考輸出，分別匯出並驗證各模組。[ONNX Runtime 的量化工具][quant]可對常數權重的 MatMul、Gather 嘗試區塊式 INT4，卷積則先用代表性語料校正靜態 INT8。須確認 iOS 建置包含所需核心。先保留時長、流匹配累加與波形輸出的浮點精度，逐一比較每一階段對聲調、停頓、重音和音質的影響。官方發布的 CAM++ ONNX 只處理聲紋，完整管線仍需移植。

V2 程式與權重採 Apache 2.0，官方下載需申請並同意[使用政策][aup]。依[第三方聲明][notice]逐項保留授權與署名，特別留意臺語資料的 CC BY-ND 3.0 TW。使用真人聲音須有明確授權，對外發布須標示 AI 合成語音。

## 實機驗證

同一台 iPhone 固定系統版本、語速和語料，分別在純語音與 Companion 同時渲染、辨識及生成文字時測試。短答、長句、破音字、生僻字與數字各自統計，冷啟動與暖機分列。比照 [ZonosVoiceTests](../../Tests/ChatTests/ZonosVoiceTests.swift) 記錄首包、首個可聽樣本的到達時間、即時率（合成秒數除以輸出秒數）、播放斷流與記憶體峰值。另以 Instruments 追蹤連續朗讀時的耗電與熱降頻。以現有語音路由為對照，報告中位數和第 95 百分位，另以臺灣華語母語者盲聽核對錯讀，避免語音辨識轉寫掩蓋同音或聲調錯誤。

[breeze]: https://huggingface.co/MediaTek-Research/Breeze2-VITS-onnx
[android]: https://github.com/mtkresearch/BreezeApp/blob/main/docs/setup/installation.md
[files]: https://huggingface.co/MediaTek-Research/Breeze2-VITS-onnx/tree/main
[tokens]: https://huggingface.co/MediaTek-Research/Breeze2-VITS-onnx/blob/main/tokens.txt
[artifact]: https://huggingface.co/MediaTek-Research/Breeze2-VITS-onnx/blob/4592eb1dc4222707c7a6482d3df4bc263c441041/breeze2-vits.onnx
[checker]: https://onnxruntime.ai/docs/tutorials/mobile/helpers/model-usability-checker.html
[mobile]: https://onnxruntime.ai/docs/tutorials/mobile/
[blue]: https://huggingface.co/OpenFormosa/BlueMagpie-TTS-v2
[markup]: https://github.com/OpenFormosa/BlueMagpie-TTS-v2/blob/main/docs/markup.md
[control]: https://github.com/OpenFormosa/BlueMagpie-TTS-v2/blob/main/docs/tutorials/03-control.md
[inference]: https://github.com/OpenFormosa/BlueMagpie-TTS-v2/blob/main/docs/inference.md
[quant]: https://onnxruntime.ai/docs/performance/model-optimizations/quantization.html
[aup]: https://openformosa.com/acceptable-use/
[notice]: https://github.com/OpenFormosa/BlueMagpie-TTS-v2/blob/main/NOTICE.md
