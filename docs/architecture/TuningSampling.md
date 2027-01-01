# Local decoding and token diagnostics

A tuning trial uses the same GGUF loader, template, tokenizer, memory governor and decoding loop as local chat. The entry points are [LocalEngine.generate](../../Intelligence/Runtime/LocalEngine.swift), [RuntimeTuning](../../Intelligence/Runtime/RuntimeTuning.swift) and [SamplingPipeline](../../Intelligence/Runtime/Sampling.swift). The native interface is the [bundled llama header](../../Vendor/llama.xcframework/ios-arm64/llama.framework/Headers/llama.h). The ranges below describe this integration. They are neither recommendations for a particular model nor estimates of its quality.

## Backend boundary

`SamplingBackend.supports` lists capabilities wired through each app adapter. Automated search requires both a controllable seed and an ordered chain.

| Adapter | Available in this integration | Search |
| --- | --- | --- |
| Local GGUF through llama | Native stages, explicit seed, generation constraints and optional logit observation | Yes |
| Apple Foundation Models | The existing `AppleModel` sets response limits and requests greedy decoding for short completions, titles, study and summary. Its typed responses use the system's generation interface. | No |
| Custom provider | Provider routing and returned content are handled separately. The app has no verified sampler contract for arbitrary endpoints. | No |

The GGUF adapter excludes eta sampling, epsilon sampling, Top-A, tail-free sampling, length penalty and hard no-repeat n-grams. Mirostat's learning rate named eta has a different meaning from eta sampling. The custom repetition signal detects a recurring trigram and never imposes a hard n-gram ban. The grammar path accepts an explicit GBNF string. It has no automatic schema compiler or tool execution layer.

A missing `RuntimeTuning.sampling` decodes as the default `SamplingPolicy`, preserving previously saved settings. The actor owns a fresh sampler chain for every generation. It may retain model weights across lab trials. Sampler state and the context's KV history are local to each request. The lab supplies explicit settings, suppresses generation-history and cache-shape writes, and fails oversized inputs instead of dropping earlier turns or trimming instructions. Chat can shorten history to fit. For a comparable experiment, record the exact instruction, ordered history, prompt and effective token limits.

## Order and validation

The following steps describe execution order.

1. The governor bounds context, batch size, threads and GPU offload. The engine applies the request limit and reserves room in context for the prompt. The effective output cap can be smaller than the saved maximum.
2. The pipeline validates the policy against the effective controls. It checks model-specific token IDs against the loaded vocabulary. An invalid policy, a missing required sampler or a grammar parse failure ends the request.
3. At positions below `minimumTokens`, the engine masks the vocabulary's end-of-generation tokens. A fixed prefix then applies any token biases and grammar constraints.
4. Explicit greedy requests and zero temperature select the largest remaining logit. They bypass the reorderable stages, stochastic penalties and random draw. For positive temperatures the pipeline constructs the ordered stages below, omitting inactive optional stages.
5. Exactly one terminal selector chooses a token. The engine uses the normal distribution sampler, one of the two Mirostat versions or native Adaptive-P. The selected token advances sampler history once. The application handles end tokens, stop text, cancellation and the output cap separately.

A valid order contains one temperature stage and no duplicate stages. Active sequence penalties require their corresponding stages. Top-K, Top-P and Min-P can be excluded from a custom order. Their saved scalar values then have no effect. The four predefined search orders are shown with optional stages included.

| Index | Order before the terminal selector |
| --- | --- |
| 0 | Top-K → Top-P → Min-P → penalties → DRY → typical → XTC → sigma → temperature |
| 1 | Penalties → DRY → Top-K → temperature → Min-P → Top-P → typical → XTC → sigma |
| 2 | Temperature → Top-K → Min-P → Top-P → typical → XTC → sigma → penalties → DRY |
| 3 | Top-K → penalties → DRY → Min-P → typical → Top-P → XTC → sigma → temperature |

With optional stages disabled, order 0 reproduces the original Top-K → Top-P → Min-P → penalties → temperature sequence. A filter can remove a token permanently for that draw. A later repetition penalty can redistribute probability among survivors but cannot bring a discarded alternative back. Fixed positive temperature preserves logit rank and changes probability ratios. Temperature before Min-P therefore changes the retained set, while temperature after Min-P changes the relative odds within that set. Applying penalties or entropy measurements before Top-K may scan the entire vocabulary and raises the cost of that configuration.

## Effective controls

The **default** column describes a new automatic configuration. Values use tokens unless stated otherwise. All endpoints are inclusive except where explicitly specified. The [search space](TuningSearch.md) varies only a subset of these controls. Remaining values stay fixed within a search.

| Control | Default | Accepted values and semantics |
| --- | --- | --- |
| Temperature | 0.70 | 0–2. Positive fixed temperature divides logits by the selected value. Zero requests greedy selection. |
| Dynamic temperature | Delta 0, exponent 1 | Delta 0–min(T, 2−T), exponent 0.1–5. A positive delta selects native `temp_ext` at the temperature stage. The backend uses entropy to vary the scale. |
| Top-K | 40 | Integer 1–200. Retain at most K candidates ordered by logit. |
| Top-P | 0.90 | 0.01–1. Nucleus truncation on the current candidate distribution. A value of 1 leaves the distribution intact. |
| Min-P | 0.05 | 0–1. The threshold is relative to the current maximum probability. Zero disables this cutoff. |
| Typical-P | 1 | 0.01–1. Values below 1 enable native local typicality filtering by proximity of surprisal to entropy. |
| XTC | Probability 0, threshold 0.1 | Probability 0–1, threshold 0–0.5. Positive probability enables stochastic exclusion of high-probability choices. The native stage receives the same seed as the terminal selector. |
| Top-n sigma | 0 | 0–10. Positive values enable the native logit spread cutoff. |
| Repetition multiplier | 1.08 | 1–2. The native penalties sampler scales previously seen token logits according to sign. A value of 1 disables the multiplicative term. |
| Frequency and presence penalties | Both 0 | Each −2 to 2. The native stage applies a frequency term based on occurrences and a presence term for a previously seen token. Positive values discourage reuse. |
| Repetition window | 0 | Integer 0–8192. Zero selects the legacy window `min(64, max(32, effectiveOutputCap))`. To disable the whole stage set repetition to 1 and frequency and presence to 0. |
| DRY | Multiplier 0, base 1.75, allowed length 2, window 512 | Multiplier 0–4, base 1–4, allowed length 1–32 and window 1–8192. A positive multiplier requires a window longer than the allowed length. The native sampler penalizes repeated sequences. |
| DRY breakers | Newline, colon, double quote and asterisk | Up to 64 nonempty strings, each at most 256 UTF-8 bytes, without NUL. Breaker setup scans the vocabulary. |
| Seed | −1 | −1 requests a fresh random integer. Explicit values range from 0 to 2,147,483,647. The effective run records the resolved seed for a stochastic draw. |
| Mirostat | Off, tau 5, eta 0.1 | Version 1 or 2. Target surprise tau 0.1–10 and adaptation rate eta 0.001–1. Version 1 uses 100 tokens for its slope estimator. Both versions require positive T and exclude Top-K, Top-P, Min-P, typical, XTC, sigma, grammar and both adaptive modes. |
| Native Adaptive-P | Target −1, decay 0.9 | −1 disables the selector. Target 0–1 and decay 0–0.999 control native adaptation toward a target probability. This selector owns the draw. |
| Feedback temperature | Off | Experimental bounded controller described below. Both adaptive modes require a positive temperature, no grammar and zero temperature delta. They exclude one another. |
| Output budget | Maximum 8192, minimum 0 | Configured maximum 32–8192, further limited by context, request and governor. Minimum must be nonnegative and strictly smaller than the effective cap. It suppresses EOG only. Stop strings and interruption may still end output earlier. |
| Stop strings | No custom strings | Up to 32 nonempty strings of at most 256 UTF-8 bytes each, without NUL. Appended to the five built-in model delimiters. Matching occurs on decoded text. |
| Bias table | Empty | Up to 1,024 unique nonnegative vocabulary IDs. Each additive float bias lies in −100 to 100. |
| End-token bias | 0 | −100 to 100, added to every token identified by `llama_vocab_is_eog`. A token-specific bias on the same ID is additive. |
| Grammar | Empty | GBNF with a `root` rule, at most 16,384 UTF-8 bytes, without NUL. Excludes minimum length, custom stops, XTC, Mirostat and both adaptive modes. A valid prefix may still end at a length limit. Validate the completed output against the task's schema. |

Top-P, Min-P, typical and XTC use a minimum keep count of one. Repetition and DRY history start with generated tokens. The pipeline does not pre-seed them with the full prompt. A fixed seed aids replay on the same runtime, yet changes to hardware kernels, precision, template or model weights can change the sampled path.

## Experimental feedback temperature

`SamplingFeedback` and `AdaptiveTemperature` implement a separate experimental sampler at the temperature position. They use the distribution available at that point. Any earlier truncation changes the signal.

- Compute normalized Shannon entropy and the difference between the two largest probabilities. Refresh at each token for arrays of up to 256 candidates and every eighth position for larger arrays. Between refreshes reuse the most recent measurement.
- Keep the last 64 accepted token IDs. Mark recurrence when the final three IDs match an earlier non-overlapping triple.
- Allow at least eight positions between mode changes. A recurrence, or normalized entropy below 0.12 with margin above 0.8, requests the warmer mode. Entropy above 0.82 with margin below 0.1 requests the cooler mode. The open interval (0.22, 0.72) returns to neutral. Other measurements retain the previous mode.
- For a mode in {−1, 0, +1}, target `min(2, base × (1 + 0.12 × mode))`. The applied value is 75% of the previous value plus 25% of the target, starting at the base. Missing or invalid measurements and single-candidate measurements restore the base and clear the smoothed adjustment.

These constants define a testable intervention. Their existence provides no evidence of improved dialogue or reasoning. Compare the same prompts, seeds, chain position and weights with the controller enabled and disabled. A recurring trigram may be required syntax. Entropy measures dispersion over possible tokens and cannot establish factual accuracy, semantic repetition or user intent. The controller has no learned personality mapping, semantic feedback, context-length feedback or explicit opening and closing phases. Request-level deployment has separate [profile checks](TuningProfiles.md).

## Reading a trace

The production path calls `llama_sampler_sample` directly when there is no grammar and the minimum-length mask has expired. With `lab` and `trace` enabled, the engine records up to the first 128 sampled positions. It takes logits from `llama_get_logits_ith`, applies native chain stages in sequence and accepts the chosen ID once. A grammar or minimum length can also require explicit stage execution without retaining diagnostic rows. A trace can include a final EOG draw excluded from the output token count.

For each stage, finite logits define the observed candidate set. Subtract its maximum logit, exponentiate and normalize in double precision. The numerical observer reads the resulting stage distribution independently of the backend's cached probabilities. It records the following fields.

| Field | Interpretation |
| --- | --- |
| `tokenIndex`, `stage` | Zero-based sampled position and stage name. `raw` precedes the EOG mask, biases and grammar. Disabled optional stages leave no row. |
| `count`, `entropy` | Finite candidate count and Shannon entropy in nats. `effectiveCandidates` equals exp(entropy). `normalizedEntropy` divides by log(count) and is zero for a singleton. |
| `top`, `topProbability`, `margin` | Up to five vocabulary IDs ranked by stage logit with normalized probabilities, probability of the leader, and the gap to the runner-up. The missing runner-up has probability zero. |
| `retainedMass` | Sum of the original raw probabilities of IDs still carrying finite logits. A temperature change can affect entropy while retaining all mass. A filter can reduce mass even when the surviving probabilities are subsequently renormalized. |
| `token`, `logProbability` | Present when a sampler has selected an index. Log probability refers to the normalized stage logits. Greedy and other specialized selectors can use a different actual selection rule. |
| `temperature` | Configured scale or the feedback controller's latest applied value. Rows before feedback at a given position can contain the previous value. Native dynamic temperature exposes only its configured base here. |

Full-vocabulary inspection adds allocation, reduction and serialization costs. Keep trace runs separate from latency and throughput benchmarks. Trace-enabled experiments are ineligible for promotion. The optional observer parity test in [SamplingTests](../../Tests/ChatTests/SamplingTests.swift) requires the public SmolLM2 135M Q4_K_M fixture on the simulator. It compares seeded output and stage order, then exercises adaptive sampling with DRY and a constrained grammar.

## Quantization and reproducibility

A lab run records `llama_model_n_params` and a SHA-256 vocabulary signature computed once per resident model after timing. The signature covers the chat template, token IDs, scores, attributes and token spellings. The public vocabulary API omits some tokenizer implementation details, including complete BPE merge tables. Retain the model SHA-256, repository revision, file quantization and runtime build alongside this signature.

For paired quantization diagnostics use the initial raw distribution for identical, tokenization-compatible inputs. Later tokens can follow different sampled histories. [TuningAnalysis](TuningAnalysis.md) specifies the limits of top-five comparisons. The opt-in [RequantizationTests](../../Tests/ChatTests/RequantizationTests.swift) uses `TUNING_SOURCE` to derive a cached Q3_K_M file from an existing higher-precision installation. It verifies the source digest, output GGUF type, Q3_K tensors and derived checksum. Deriving Q3 from Q4 compounds quantization errors. Such a pair measures the extra transformation on that particular source and cannot characterize direct quantization from the original floating-point weights. No per-quantization logit correction or hard-coded best parameters are applied.

