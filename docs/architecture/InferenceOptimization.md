# Offline inference optimization

The lab compares executable sampling policies on one verified local GGUF at a time. A search winner is a hypothesis. The live route can only read a separate, explicitly activated, validated version. The runner does not change the user's manual settings, generation history or selected model.

## Code map

| Component | Responsibility |
| --- | --- |
| [Sampling contract](TuningSampling.md) | Effective parameters, llama.cpp adapter, order, diagnostic traces and dynamic decoding |
| [Search methodology](TuningSearch.md) | Coordinates, conditional dimensions, reproducible proposals and budget allocation |
| [Dataset](TuningDataset.md) | Authored prompts, languages, split boundaries, exact checks and human evaluation |
| [Analysis](TuningAnalysis.md) | Paired contrasts, uncertainty, quantization comparisons, sensitivity and Pareto selection |
| [Profiles](TuningProfiles.md) | Evidence checks, request matching, version history and rollback |
| [Lab](TuningLab.md) | Experiment design, interactive review and exports |
| [Measurements](../verification/inference/Results.md) | Device and weight provenance, observations and limitations |

## Protocol and scheduling

`TuningExperiment` is the serializable experiment state. Its deterministic scheduler requests one missing (candidate, case, seed) key at a time. The baseline is candidate 0. It sees every search prompt with the first seed. A search budget counts proposed configurations in addition to the baseline. The search method determines the case quota and which candidates survive each rung. The random proposal stream is separate from the blinded display salt. Guided methods pause for missing human judgments. No held-out output is supplied to a proposal.

Objective search uses mean case score with rejected arms ranked below legal scores. The quality goal uses that mean directly. The other goals assign 90% to quality and up to 10% to one bounded performance term. Balanced uses the reciprocal of one plus the average of mean elapsed time and mean first-token latency. Low latency uses just first-token latency, power saving uses elapsed time as a duration proxy, and performance uses mean token rate divided by one plus that rate. These are declared selection policies, not learned weights or measurements of electrical energy. Report raw metrics alongside any utility. No candidate is selected if all final arms fail.

One finalist is frozen after search. For validation, held-out and regression, the scheduler alternates which arm runs first across successive prompt and seed indices. Seeds are the lower 31 bits of the study seed plus multiples of 104729. There are three draws per prompt per arm. Treat the prompt as the statistical unit. Report rejected generations, ties and missing metrics. Never report a ranking on the search set as evidence of generalization. Keep a new untouched test set for a subsequent design cycle if the existing held-out cases informed design changes.

`TuningSession` admits one local study at a time. It verifies the weight file before generating. A four-token warm-up on each start or resume removes first-load effects from the scored rows and is charged to the budget. The runner debits generated tokens, reserves the next output limit before dispatch, and accounts for elapsed wall time within each run segment. Paused time is excluded. A monitor checks active state, low-power mode, thermal state, memory pressure, the memory governor's abort condition and a discharging battery below 25% during inference. There is no entitlement to run a background search. A resource interruption preserves completed trials and releases weights. Resume is explicit. A crash can lose an unfinished trial and its partial cost. Time limits are cooperative, not real-time deadlines.

## Evidence on disk

Each model has an app-private directory under Application Support/InferenceLab excluded from backup. An atomic version-1 JSON manifest contains the configuration, device and runtime identity, corpus and evaluator versions, candidate pool, current rung, warm-ups, votes, failures, budgets and ordered trial UUIDs and hashes. A trial is a protected JSON file with the suffix `.trial`. The writer appends new records before replacing the manifest. The reader verifies SHA-256, record identity, ordering metadata and candidate bounds. A running manifest reopens paused. An interrupted append can leave an unreferenced file. Hashes detect corruption, not malicious rewriting of both the files and manifest.

Export writes a self-contained `experiment.json`, a `configurations.json` array and `evaluation.csv` in temporary storage. Only the JSON contains complete case text, output, runtime settings, token observations when requested and the study state. Preserve the JSON for reproduction. A decision to share files is separate from running the study. All bundled examples are authored fixtures. Local custom cases are described below. No conversation archive is imported. A manually configured grammar or stop sequence can contain sensitive text and is included in the export.

## Benchmark discipline

Use a fixed device, weight hash, build and tokenizer. Document battery, thermal conditions, context, prompt template, output limit, CPU threads, GPU layers and KV settings. Run the same split, seed and task with the same non-sampling settings. Inspect the effective values in each run before attributing differences to sampling. A cold model load, warm prefill and token generation are different measurements. Per-trial inter-token percentiles describe that generation only. A missing rate for a one-token completion is unavailable. Peak footprint is sampled process memory, not a hardware high-water mark. No energy measurement is inferred from throughput, battery percentage or simulator timing.

Use a separate trace run to inspect distributions. Instrumenting token candidates changes execution cost. Restrict cross-quantization comparisons to confirmed matching provenance, tokenizer and prompt prefix. A lower precision derivative of an already quantized parent only measures that additional conversion. A comparison with original high-precision weights requires those actual weights. Neither token entropy nor a preference vote measures factual confidence.

## Reproduction on iOS Simulator

Run the Veloxity scheme with ChatTests in Debug on a simulator that already has a verified matching model. In Xcode test runner environment variables omit the `TEST_RUNNER_` prefix. With xcodebuild use the prefix. Keep the same app data container between runs. Tests never need production conversations.

1. If using the derivative described in the measurement report, explicitly run the requantization test with `TUNING_SOURCE` set to the installed parent SHA-256. This produces a cache-only GGUF and metadata sidecar. Verify the resulting digest. No registry entry is installed.
2. Run `TuningSessionTests/testOfflineSearch` with `TUNING_TARGET` set to the chosen digest, `TUNING_TASK=math`, `TUNING_METHOD=tpe` and `TUNING_COUNT=5`. The harness fixes a 2,048-token requested context, CPU execution, batch 256, seed 42, a 600-second segment and 32,768 generated tokens. Inspect effective settings in the JSON. A paused objective study fails the completion assertion by design. Supply `TUNING_RESUME` with its UUID on the same compatible build to extend the budget. Never rewrite the metadata to force compatibility.
3. For a controlled contrast change the method to `ablation`. For human review select a subjective task. Blinded ratings must come from actual evaluators. Incomplete reviews remain paused. For paired traces, run `TuningSessionTests/testPairedTrace` with both hashes.
4. The harness copies exports into the test app's Caches folder using the experiment UUID as a prefix. For a completed objective study run `python3 scripts/inference/summarize.py path/to/experiment.json`. The script needs no network access. Preserve the command, environment and report with the raw export. Exact bitwise generation across hardware, runtime builds and floating-point kernels is not guaranteed.

## Fixed-point A/B testing and imported cases

Select **Compare with current settings** to test one edited sampler against the model's saved manual configuration. The proposal is stored as a one-point grid in `search.fixedPoint`. The two arms share context length, output cap, compute settings and evaluation seeds. Editing only execution parameters cannot create a distinct sampling treatment. Changes made in the Sampling pane are used for the comparison and do not overwrite the saved runtime configuration. In the XCTest harness, `TUNING_EOS=2.0` selects the same one-point design and adds two logit units to end-of-generation token IDs for the candidate. This is a diagnostic intervention, not a recommended bias.

Expand **Dataset** to choose a JSON file through Files. The app reads only the chosen file. It embeds a canonical snapshot under a content-derived `custom-` identifier so later edits to the file cannot alter a resumed trial. Imported studies are research-only. Removing the selection switches a new study back to the bundled dataset. Exported experiments include the selected text, answers and any provided history. Only use authorized evaluation content. Do not supply personal conversations.

The file is a UTF-8 JSON array of four to 256 independent `TuningCase` objects, at most 262,144 bytes. Choose one task and version. Include each of `search`, `validation`, `heldOut` and `regression`. Use unique ASCII case identifiers, unique prompts, an explicit source, language, difficulty 1–3, task-specific limit and alternating pairs of `User: ` and `Assistant: ` strings. Objective cases require an answer accepted by the existing evaluator. Subjective cases omit the expected answer. Textual duplicate checks cannot detect paraphrased leakage or certify provenance. The companion Python summary command is restricted to known built-in objective datasets.

For an importable example, extract only the authored cases from a retained math study. Do not use any resulting study as independent confirmation of the original data.

```sh
python3 - <<'PY'
import json
from pathlib import Path
study = json.loads(Path("docs/verification/inference/math/experiment.json").read_text())
cases = {r["example"]["id"]: r["example"] for r in study["records"]}
Path("cases.json").write_text(json.dumps(list(cases.values()), ensure_ascii=False))
PY
```

## Current limits

Only the local llama path has a reproducible search contract. Foundation Models and external providers are excluded. The bundled corpus is deliberately small. With the current simultaneous bound, an objective study needs more than 2 ln(40m) independent held-out prompts even for a perfect mean gain, where m is the number of comparisons. Only arithmetic can clear that mathematical minimum with the shipped cases, and only up to ten comparisons. The lab warns when activation is impossible. This is a feasibility check, not a power calculation. An actual improvement smaller than one needs many more cases.

The runner supports manual study selection, explicit activation of qualified profiles and rollback. It does not automatically deploy new weights or parameters. There is no verified cross-family inheritance, learned personality mapping, semantic hallucination detector, interactive code execution, online external judge or measured energy consumption. The experimental adaptive temperature controller uses concentration, entropy and repeated trigrams. It has no learned phase schedule or evidence of improved conversational quality. Naturalness, humor and emotional continuity require genuine blinded ratings. A style checklist does not supply a ground-truth score. The 12-turn recall items are scripted context tests, not evidence of long-running agent performance.

Runtime-specific revalidation is strict. The current code hashes the embedded llama executable and binds the app build and chain version. Rebuilds can invalidate a study. The scripted test runner records interruption causes on new runs. Existing manifests with no such events remain readable. A stopped study should be resumed in the original test product. Only the bundled evaluator and exact bundled corpus are eligible for release. Custom JSON datasets are intended for local research.

