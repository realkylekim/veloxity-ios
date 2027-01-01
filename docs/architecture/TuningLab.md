# Inference Tuning Lab

## Open a study

Open **Local Model Hub → Installed**, choose an installed text model, then open **Runtime → Inference Tuning Lab** in Model Intelligence Studio. The entry is unavailable for a standalone vision projector, an uninstalled model, a model with a compatibility issue or a running Studio benchmark. This workspace drives the bundled llama runtime. An Apple Foundation Models session or an external provider cannot supply this lab's sampler chain and token observations.

The model name, architecture, quantization and digest prefix identify the study subject. The full weight digest and repository revision travel with the exported experiment. Experiments use the versioned examples in [TuningDataset.md](TuningDataset.md). The lab does not read chat history, memories or Dot journals. A reviewer can see the built-in prompts and the model's visible answers.

## Set up a controlled comparison

1. In **Search**, select a task and inspect the sizes of the four dataset partitions. Choose a method and a goal before examining generated answers. See [TuningSearch.md](TuningSearch.md) for the exact proposal algorithms. Objective tasks allow a cost-aware goal. **Shorter runtime** uses elapsed time as a proxy and supplies no evidence about energy consumption.
2. Set the candidate, time and generated-token budgets. The candidate count excludes the baseline. Per-case generation limits, warm-up tokens and repeated validation seeds make token cost different from candidate count. The study seed controls proposals and the evaluation seed sequence. The same example and seed pair drives each matched comparison.
3. Expand **Search ranges** to narrow the continuous and integer dimensions. A fixed range holds a coordinate constant. The order, adaptive policy and DRY switches control whether the algorithm may vary those choices. The available options follow the current sampler. Automatic order exploration uses registered order presets. A manually reordered chain outside that set keeps its order.
4. Open **Sampling** to edit the baseline. The initial values come from the model's current runtime configuration. Number fields show their allowed ranges. Reorder stages with the arrows. At a temperature of zero the greedy sampler bypasses probability truncation and penalties. Mirostat uses a restricted chain. Adaptive-P, adaptive temperature control and dynamic temperature have mutually exclusive conditions. A nonempty grammar constrains the sampler. The runtime validates the assembled policy before use.
5. Select **Save draft** to store a configuration for this model. Reopen it from **Search → Drafts**. A draft has no effect on ordinary chat. For experiments intended to qualify for deployment, keep the baseline equal to the current user controls.
6. Choose **Run experiment**. The lab verifies the model file, measures a warm-up and schedules actual generation. The results page lists completed trial records, generated tokens and elapsed time. The pause button includes the count of recorded outputs. Pausing during a generation discards that incomplete output.

### Paired mode and data selection

**Compare with current settings** switches to a single fixed sampling proposal. It locks compute and generation limits to the manual baseline. An unchanged proposal disables launch. The dataset disclosure lists the four split sizes and accepts an explicit local JSON selection. See [the study contract](InferenceOptimization.md#fixed-point-ab-testing-and-imported-cases). A warning explains when the number of independent prompts rules out activation even with a perfect result. The warning does not replace the final evidence gate.

### Constraint fields

The sequence breaker and stop fields accept JSON arrays of strings. Breakers delimit DRY matches. Stops terminate visible generation. A logit bias table is a JSON object with decimal vocabulary IDs as keys and finite numerical offsets as values. Token IDs depend on the exact tokenizer. An empty object clears the bias table. The grammar field accepts raw GBNF text with a root rule. JSON structure and policy bounds are checked before starting. Token IDs and grammar compilation also require the loaded model. Invalid constraints can therefore stop a study at runtime.

### Pause and recover

Closing the lab or losing foreground activity requests a pause. The scheduler may also pause for battery, thermal or memory limits. Reopen **History** and select the experiment by its ID prefix. Check the reason before choosing **Resume**. On a budget stop, the added minutes and tokens shown in Results extend that experiment. An ordinary pause retains the original limits. A model, runtime, evaluator or dataset mismatch prevents continuation. A failed run keeps its failure history even after a retry. Start a clean replication before seeking deployment.

## Interpret the evidence

The split selector changes the cohort used for the charts and comparisons. The search split trains the proposal process. Validation, held-out and regression results concern the finalist and baseline. Repeatedly inspecting a held-out split and choosing further parameters against it compromises its independence. Use a fresh dataset version when developing against previously inspected test examples.

- **Candidate 0** is the baseline. Select a row or a point in the quality–latency plot. The table reports sample count, mean objective score and mean time to first token in seconds. Short halving rounds have fewer observations. Treat their intermediate scores as provisional. A dash indicates absent data. The Pareto marker requires matched search records and may incorporate speed and peak memory beyond the two displayed axes.
- **Score distribution** bins complete, matched candidate means. The search curve displays the best observed score by candidate index. It does not predict a quality ceiling. The sensitivity chart uses controlled contrasts, and the temperature–Min-P grid shows sampled cell means. Empty regions have no measurements.
- **Paired differences** report a simultaneous confidence interval, case-level wins, ties and losses, the adjusted p value, median difference, sample dispersion and available effect size or seed variance. See [TuningAnalysis.md](TuningAnalysis.md). A high raw mean or a single favorable pair cannot establish superiority.
- **Trial history** allows chart selection or step-by-step navigation among generated outputs. Inspect the exact input, seed, output, expected answer where defined, rejection state and effective runtime values. Time to first visible text can differ from first-token latency. Inter-token percentiles use the captured intervals for that generation. Peak memory is sampled process footprint.
- **Token inspector** must be enabled before starting. Select a stage and token to inspect observed candidate counts, entropy in nats, normalized entropy, effective count, retained mass, leading probabilities, margin and any available selected-token log probability. Distribution concentration cannot establish factual correctness. Tracing adds overhead and disqualifies that run from deployment. Repeat without tracing for performance comparisons.

### Blind review

For subjective tasks, choose **Blind comparison** when the search requests review. Assign a distinct reviewer number to each evaluator. Review the prompt, history and rubric, then choose A, B or Tie. Reviewers should work independently. Each candidate's side is randomized and the interface hides candidate metadata until the current reviewer finishes the cohort. Reviewer numbers are local pseudonyms, with no remote authentication or guarantee of independent human judgment. Complete the same panel of reviewers across the cases for each candidate. Resume the search after entering ratings. Keep raw exports away from blinded reviewers until ratings are final.

### Compare, reproduce and deploy

Use **Compare** on a selected candidate to choose another experiment or model and a reference candidate. Inspect changed configuration fields and step through matched generations. The comparison requires a common task, dataset, evaluator, device, runtime, tracing mode, prompt, history, instruction, seed and engine. Different quantities of work or differing tokenizer behavior may still affect performance. Cross-model output comparisons are descriptive. They do not isolate the causal effect of a quantization change.

**Use as a new baseline** copies a candidate into the editable workspace. Review the task, method, goal, budgets and search bounds before running another experiment. Use **Prepare export** and then **Share** to explicitly send the experiment manifest, configurations and CSV to a destination you choose. The manifest includes generated text, model metadata and blind-review information.

**Apply validated profile** appears only when the selected configuration passes the eligibility checks in [TuningProfiles.md](TuningProfiles.md). Confirmation activates a scoped profile. The lab records the active candidate when it matches the current experiment. **Restore previous profile** in Search rolls back the most recent profile activation. Experimental runs, trace-enabled diagnostics and drafts remain separate from production controls.

## UI verification

The simulator must already contain a registered SmolLM model. The UI tests never fetch weights. Run the following from the iOS project root.

```sh
xcodebuild test -project Veloxity.xcodeproj -scheme Veloxity \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' \
  -only-testing:ChatUITests/TuningLabUITests/testInferenceTuningLab
```

The navigation test checks the installed-model route, workspace controls and stage reordering. The separate `testTuningLabRunAndPause` test starts a real experiment in the simulator, waits for at least one recorded result and checks that a pause exposes the resume action. It leaves a local experiment record. Both tests attach screenshots to the test result bundle.
