# Local inference profiles and release gating

## Ownership and identity

`RuntimeTuning` remains the persistent manual configuration for each GGUF. The local lab maintains a separate version 1 archive at `sampling.profiles.<SHA-256>` in app preferences. A saved draft captures the complete tuning, date, UUID, model record, hardware class and inference runtime version. Consecutive duplicate drafts are coalesced. Drafts never activate on save. Unknown schemas and unreadable archives fail closed without overwriting the stored data. Existing manual settings continue to load independently.

A promoted version adds a proof linking back to the experiment UUID and candidate index. It records the task, evaluated languages, dataset and evaluator versions, compute parameters, measured output budget, largest evaluated prompt, tokenizer fingerprint, actual parameter count, backend, paired held-out statistics, median time to first token and median elapsed time. The LocalModel identity includes revision, file, weight digest, declared architecture and size. Its file determines the quantization label. The verified GGUF digest covers the embedded tokenizer and chat template. The app checks registry membership, verified status, file size and modification date again without hashing gigabytes on every request.

## Release policy

A candidate remains experimental while evidence is incomplete. The Lab exposes activation only for a qualifying finalist. The explicit activation command reopens the persisted manifest and checks its trial digests through `TuningRegistry.load`. The release policy is conservative.

- Require the current manual baseline, diagnostic tracing disabled and a completed, failure-free experiment on the same verified model, hardware, app/runtime build, sampler chain version, dataset and evaluator. Require an objective answer key, search observations for both arms and selection as the final candidate.
- Require distinct matched seeds and exactly one record for every validation, held-out and regression example, arm and declared seed. Recompute the scores from the bundled prompts, expected answers and actual output. Reject incomplete measurements, mixed compute configurations, cold starts, thermal changes, tokenization changes or rejected finalist output.
- Require a positive mean validation difference, a significant held-out comparison using the larger of the search budget and actual comparison count, and zero regression cases lost. Grouped outcomes for each seed and tested language must not deteriorate. Each held-out language must appear in all three evaluation splits. These checks do not imply independent statistical significance within every language.
- Median elapsed time and median time to first token may rise by at most 10 percent. The 95th percentile of elapsed time may rise by at most 20 percent. These are engineering acceptance ceilings. No claim of optimal latency or energy savings follows from passing them.
- Exclude custom grammar, bias tables, EOS bias, custom stops and forced minimum length from automatic request selection. These controls are sensitive to the intended output contract.

The conservative confidence interval can exclude every candidate in a small study. There is no fallback that promotes the highest observed score when the gate fails. Human-rated tasks remain experimental even if reviewers express a preference. This gate does not certify personality interpolation or transfer between different precisions.

## Request matching and rollback

`HybridRuntime` passes a mode to `LocalEngine` for the ordinary local text route. Lab trials, explicit tuning overrides, greedy calls, images and thinking mode bypass the resolver. General chat does not infer personality from conversation content. Only self-contained, tightly matched English or Traditional Chinese integer arithmetic prompts without prior chat history get the math route. Explicit task modes use on-device language recognition with a minimum 0.90 hypothesis score. No prompt or private history is retained by profile selection.

The resolver runs after actual prefill. A matching version must still satisfy the original manual settings, measured context, batch, CPU thread count, GPU layer count, KV format, language, prompt-token ceiling and output budget. The device must be nominal and outside Low Power Mode. On a match, only sampler controls and the measured output cap are overlaid. The live memory plan and the user's seed policy remain authoritative. A request with insufficient available output space falls back unchanged.

The activation ledger stores task-scoped version references in order. Rollback pops the most recent activation on the model, exposing the preceding reference for that task. If there is no earlier match, manual tuning applies. The original records remain available for review. A mismatch after an upgrade suppresses the overlay and calls for a new experiment. No family-wide inheritance, silent migration of validation evidence or remote deployment occurs.
