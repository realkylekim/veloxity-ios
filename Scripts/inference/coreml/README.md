# 可持續解碼的 Core ML 語言模型

這條路徑用一份自訂 ML Program 執行所有 Transformer 層，從原始 Safetensors 讀取權重。Swift 端透過既有 GGUF 的 `vocab_only` 介面取得詞表、特殊詞元與聊天模板，取樣使用 Veloxity 的共用管線。選用 Core ML 時仍須保留配對的 GGUF 檔案，不會在記憶體另載 GGUF 的推理權重。模型檔和轉換環境都不納入 app。

## 重現這次驗證

測試機為 Apple silicon、macOS 27.3、Xcode 27.2、Python 3.12。請在 iOS 專案根目錄執行。coremltools 9.0 會提示 PyTorch 2.9.1 超出官方測試版本，以下紀錄使用這組版本。資料來自 [SmolLM2-135M-Instruct 的固定版本](https://huggingface.co/HuggingFaceTB/SmolLM2-135M-Instruct/tree/12fd25f77366fa6b3b4b768ec3050bf629380bac) 與 [bartowski 的 GGUF](https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF)。兩者標示 Apache 2.0。這個小模型用於驗證推理正確性，無法推算 4B 在 iPhone 的改善幅度。

```bash
set -eu
tools=Scripts/inference/coreml
work=$(mktemp -d /private/tmp/veloxity-model-XXXXXXXX)
python3.12 -m venv "$work/venv"
py="$work/venv/bin/python"
"$py" -m pip install -r "$tools/requirements.txt"
mkdir "$work/source"
source_url=https://huggingface.co/HuggingFaceTB/SmolLM2-135M-Instruct/resolve/12fd25f77366fa6b3b4b768ec3050bf629380bac
for f in config.json tokenizer.json tokenizer_config.json model.safetensors
do
    curl -fLsS "$source_url/$f" -o "$work/source/$f"
done
curl -fLsS https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q4_K_M.gguf -o "$work/smol.gguf"
digest=2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d
echo "$digest  $work/smol.gguf" | shasum -a 256 -c -
echo "5af571cbf074e6d21a03528d2330792e532ca608f24ac70a143f6b369968ab8c  $work/source/model.safetensors" | shasum -a 256 -c -
package="$work/smol.vxcoreml"
"$py" "$tools/convert.py" "$work/source" "$work/smol.gguf" "$package" --context 8192 --batch 64
"$py" "$tools/validate.py" "$work/source" "$package" --long 8192 --report "$work/cpu.json" --units cpu
"$tools/smoke.sh" "$package" "$digest" cpu
shasum -a 256 "$package/manifest.json"
```

`smoke.sh` 使用獨立暫存目錄及正式 Swift 執行器，測試資料固定為上述 SmolLM2 詞元。可用 `all`、`gpu`、`ane` 分別要求 Core ML 自動選擇、CPU 與 GPU、CPU 與 ANE。只有 `cpu` 會額外跑滿 8,192 個位置、版本回退與損壞權重測試。使用 `VX_SKIP_PLAN=1` 可以略過配置分析。正式生成僅讀取已保存的執行計畫，避免診斷圖和推理模型都占用記憶體。

轉換前會比對架構、層數、注意力頭、詞元 ID、BPE 合併順序、結束詞元及模板。只有完整注意力、非交錯 RoPE 的相容 Llama、Qwen2、Qwen3 會進入轉換流程。Qwen2 與 Qwen3 含偏置和 Q/K 正規化的分支尚未跑實際權重。Gemma、Phi、Mistral、MoE、SSM 和圖像投影器不經此轉換器。配對檢查無法識別共享同一詞表與配置的不同微調版本，製作者仍須核對權重來源。

## 模型套件與載入

在 Model Hub 匯入整個 `.vxcoreml` 目錄。以 HTTPS 發布時，保留 `manifest.json` 和 `Decoder.mlpackage` 原始相對路徑，使用獨立可信管道提供本次轉換的 manifest SHA-256。Core ML 會產生套件 UUID，重新轉換後請重算摘要。下載器只讀這四個固定檔案，拒絕重新導向、URL 內的認證、查詢和片段，並限制下載量。先比對清單雜湊，再驗證每個檔案。完整性雜湊不提供發行者身分證明。匯入只使用未編譯的 ML Program，裝置自行編譯並快取。應為前一版本、暫存資料和編譯結果保留磁碟空間。一般聊天不會自動下載此套件。

狀態由單一 `MLModel` 建立。每層的 Key、Value 透過 `slice_update` 寫入 FP16 `MLState`。實體原位更新與跨引擎拷貝仍須以 Instruments 確認。一次預測的輸入是形狀 `[1,Q]` 的 Int32 ID 與 `[1,1,Q,K]` 的 FP16 因果遮罩。位置為 `K-Q..<K`，由原模型的 RoPE 表切片得到。GQA 將查詢分組，無須展開整段歷史 K/V。每次僅投影最後一個隱藏向量，輸出一列 FP32 logits。已重用遮罩與輸出緩衝區，Swift 共用取樣器直接借用經檢查的輸出緩衝區，仍會讀取完整詞表。跨作用域直接釋放舊狀態。相同作用域回退只移動游標，所有層都先覆寫新區段再讀取截至 K 的資料。取消或預測例外會清除狀態。

## 實測資料與限制

[CPU 數值比對](results/SmolLM2-macOS.json) 使用原權重的 Hugging Face FP32 前向計算作參照。Core ML 套件從原始 BF16 轉成 FP16，數值可有差異。GGUF 的 Q4 權重未參與數值比較。五個短例子涵蓋英語、繁中、程式、工具 JSON 以及思考標記。逐詞比對使用相同前文與指定下一詞元。Top-5 為兩邊前五名集合交集占比，KL 方向由參照到 Core ML。貪婪生成讓兩邊各自往下生成。長輸入為刻意重複的中英程式混合內容，於 512、2,048、4,096、8,192 個位置取樣。這些檢查不衡量工具執行成功率、真實長文檢索能力或推理品質。

[Core ML 自動選擇運算單元的數值比對](results/SmolLM2-macOS-all.json) 可用上面的 `validate.py` 命令改成 `--units all` 重現。CPU 與自動選擇都在五個例子各自生成 12 個與參照相同的貪婪詞元，四個長序列位置的首選詞元也全部相符。指定 71 個位置時，CPU 的首選詞元匹配 70 個，平均 KL 為 0.000690。自動選擇則匹配 71 個，平均 KL 為 0.00000515，困惑度為 10.9221。兩組測試共用相同模型檔。

| Mac Swift 要求 | MLComputePlan 偏好算子數 | 12 個貪婪詞元 | 8+8 分批回退對 16 個一次預填的最大 logits 差 |
|---|---|---:|---:|
| cpuOnly | CPU 1,832 | 一致 | 0 |
| cpuAndNeuralEngine | CPU 1,832 | 一致 | 0 |
| cpuAndGPU | GPU 1,832 | 一致 | 0.04433 |
| all | GPU 1,832 | 一致 | 0.04433 |

[偏好 ANE 的算子規劃](results/ComputePlan-macOS-ane.json) 由下列命令產生。這台 Mac 在 1,832 個有配置資訊的算子中，把 1,644 個列為可由 ANE 執行，實際規劃偏好全部位於 CPU。另有 1,774 個常數沒有裝置資訊。60 個 `slice_update` 和 60 個 `write_state` 都只支援 CPU，合計相對預估成本分別為 0.2479 和 0.1239。這些估值無法直接代表時間、頻寬或能耗。`crossDeviceInputEdges` 只計算圖中可配對的生產者與消費者跨裝置輸入邊，實際搬運仍須量測。

```bash
VX_COREML_PLAN_JSON="$work/plan.json" "$tools/smoke.sh" "$package" "$digest" ane
```

以上四種設定都通過重設、拒絕過期位置、取消與移除。重設後同形狀的差異為 0。不同形狀與核心可有捨入差異。CPU 上五例分批回退差異上限為 0.2265625。沒有 iPhone 熱功耗、實體 DRAM 流量、算子實際落點或 ANE 使用率。請勿將規劃算子數當作硬體使用比例。首次編譯與特化有額外峰值，單計權重和狀態會低估成本。這次 271,852,124 位元組的套件需要 188,743,680 位元組的 KV 狀態，Mac 的 GPU 載入測試程序在略過配置分析時仍曾達到約 2.69 GB RSS。

初版原生 `scaled_dot_product_attention` 圖在 Mac CPU 的 libBNNS 於大塊預填和單詞元第 449 個位置發生原生崩潰。保留相同權重及上下文，改成分組矩陣乘法與 softmax 後，完整 8,192 個位置通過。中間注意力分數受預填批量及有效歷史長度共同限制，仍可能占用暫存記憶體。這是此圖與此機器的實測，無法歸因到所有 SDPA 實作。

## 壓縮獨立實驗

`experiment.py` 只處理 210 個 Transformer 線性算子，保留詞嵌入、輸出投影、RoPE、正規化、激活值與 KV 精度。實驗套件使用 schema 0，app 匯入時會拒絕。用上方同一組參數繼續執行即可重現 [數值紀錄](results/Compression-macOS.json)。

```bash
for variant in int4 int8 lut6 sparse2of4
do
    "$py" "$tools/experiment.py" "$package" "$work/$variant" --variant "$variant"
    "$py" "$tools/validate.py" "$work/source" "$work/$variant" --units cpu --report "$work/$variant.json"
done
```

| 套件 | 大小，位元組 | 71 個指定位置 Top-1 一致率 | 平均 KL | 困惑度 |
|---|---:|---:|---:|---:|
| 原權重 FP32 計算 | — | 100% | 0 | 10.9168 |
| Core ML FP16 | 271852124 | 98.59% | 0.000690 | 10.8685 |
| INT8 每 32 個權重一組 | 172361813 | 98.59% | 0.002161 | 11.0096 |
| INT4 每 32 個權重一組 | 119277653 | 80.28% | 0.346886 | 12.0705 |
| 6 位元均勻查找表 | 139212353 | 64.79% | 0.663924 | 17.6512 |
| 2/4 結構化剪枝 | 178997129 | 5.63% | 5.302808 | 763.3165 |

小樣本及未重新訓練的剪枝結果僅用於辨識數值偏差。正式路徑未選用這些變體，檔案大小也無法直接換算為功耗或實際記憶體流量。

另以轉換器的 `--fp32-reductions` 測試保留 FP32 冪次、均值、倒平方根與加法。這組 [混合精度結果](results/MixedPrecision-macOS.json) 在 71 個首選詞元都與參照一致，KL 為 0.000694，困惑度為 10.8962。它可能引入額外型別轉換及裝置分區，尚無功耗收益證據，因此只允許離線實驗。此結果的模型摘要取自加入實驗標記前的轉換檔。

## 技術依據

- [Apple ML Research 的 Llama 3.1 Core ML 實作](https://machinelearning.apple.com/research/core-ml-on-device-llama) 提供彈性序列、因果遮罩、KV 狀態與 GPU 注意力設計。採用範圍形狀支援每個有效歷史長度，避免填充不存在的詞元。各自分離的模型實例會引入狀態轉移和額外權重，所以此版本的預填及解碼共用同一模型。
- [Core ML 狀態模型](https://apple.github.io/coremltools/docs-guides/source/stateful-models.html)、[MLState](https://developer.apple.com/documentation/coreml/mlstate)、[WWDC24 Core ML](https://developer.apple.com/videos/play/wwdc2024/10161/) 與 [WWDC23 非同步推理](https://developer.apple.com/videos/play/wwdc2023/10049/) 說明如何建立並序列化使用狀態。
- [Apple 的 Neural Engine Transformer 研究](https://machinelearning.apple.com/research/neural-engine-transformers) 討論通道優先的四維張量與 1×1 卷積。這些技巧適合另行測試靜態圖。實作保留可變長度、完整上下文及原始投影，未驗證將算子切成多段會減少跨引擎成本。
- [Core ML 配置分析](https://developer.apple.com/documentation/coreml/analyzing-a-core-ml-model-s-performance-in-xcode)、[特化提示](https://developer.apple.com/documentation/coreml/mloptimizationhints-swift.struct) 與 [壓縮 API](https://apple.github.io/coremltools/docs/source/coremltools.optimize.coreml.post_training_quantization.html) 分別支援規劃、形狀變化和獨立壓縮研究。

另有[實體 iPhone Air 的四組短測和運算計畫](../../../docs/inference/runtime.md)。這些量測 與以上 Mac 結果分開。未改變原始 4B 聊天模型的精度或權重。
