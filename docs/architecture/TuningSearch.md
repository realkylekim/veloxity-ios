# On-device hyperparameter search

The proposal generator in `Intelligence/Runtime/TuningSearch.swift` is a pure function of the search specification, baseline and ordered observations. It has no access to messages, model weights, network services or production preferences. Each search belongs to one fixed experiment scope. The caller should keep the model hash, prompt set, evaluator version, hardware, context allocation and generator seeds constant within a comparison.

## Inputs and reproducibility

`TuningSearch` accepts a method, candidate budget and 64-bit search seed. The budget counts distinct alternatives after the baseline. The maximum is 4,096. The seed controls the design independently of the model's token sampling seed. Preserve the original submitted configurations with their scores in observation order. Replay uses this order for tie handling, the surrogate fit and the next pseudorandom stream. Supply one aggregate observation per distinct candidate rather than one observation per generated response. Higher scores are preferred. Nonfinite scores exclude failed attempts from fitting while retaining their candidate keys for duplicate detection.

`TuningSpace` normalizes five adjustable intervals. A singleton interval freezes an axis. Proposed token filters and penalties are revalidated by the actual runtime policy before returning. A zero temperature represents a single greedy branch. The duplicate key uses float precision for sampler inputs and includes the chain order, adaptive mode and DRY setting. This key assumes other fields are fixed. It cannot establish that two distinct sampler chains produce different outputs on a particular prompt.

| Axis | Default search interval or levels |
| --- | --- |
| Temperature | 0.3 to 1.2 |
| Top-P | 0.8 to 1 |
| Min-P | 0 to 0.12 |
| Repetition multiplier | 1 to 1.2 |
| Top-K | Rounded integer from 10 to 100 |
| Order | Existing policy orders |
| Adaptive mode | Off or on when compatible |
| DRY | Off or multiplier above 0 through 1 |

These bounds define an initial experimental domain. They provide no quality guarantee. A manually narrowed chain retains its order. Absent stages retain their baseline values. Mirostat freezes truncation, order and adaptive mode. Grammar constraints, dynamic temperature and native adaptive-P disable proposals for the extra adaptive mode. The baseline supplies fixed settings for the remaining supported controls. The solver never replaces grammar or stop constraints. Invalid search bounds yield no proposal.

## Proposal mechanisms

- **Grid** walks the mixed-radix Cartesian product with a seed rotation and coprime stride of 73. Numeric levels are the two endpoints and midpoint. Each categorical order has one level. DRY is either disabled or set to one.
- **Random** uses SplitMix64 with a separate stream for every suggestion. **Latin hypercube** applies independent Fisher–Yates permutations with uniform jitter in each stratum. **Sobol** uses eight base-two dimensions, Gray code direction numbers and a seeded digital shift. Quantization to integer levels, validation and duplicate rejection can alter coverage after projection.
- **Bayesian** fits a Gaussian process with standardized scores on the last 96 finite observations. The kernel is an exponential of negative squared normalized distance divided by 0.72. Order and mode mismatches each contribute 0.20 to that distance. Cholesky factorization includes 0.01 diagonal noise. Acquisition maximizes posterior mean plus 1.96 posterior standard deviations. This factor controls exploration and has no interpretation as a quality significance threshold.
- **TPE** partitions observations into the best quarter and the rest. It maximizes a sum of log density ratios with smoothed categorical frequencies and univariate Gaussian Parzen mixtures. The DRY branch first estimates enablement probability and then the multiplier density among enabled samples. Sparse or strongly interacting dimensions may require ablations to interpret.
- Both surrogate methods begin with Sobol proposals until four finite observations exist. Acquisition scores up to 80 valid unseen candidates from alternating uniform and Gaussian proposals around the highest-scoring point. A bounded 256-attempt loop prevents an exhausted space from blocking the device. Returning no candidate can indicate exhausted attempts as well as an exhausted domain.
- **Local** perturbs the incumbent with clipped Gaussian noise of standard deviation 0.25 divided by the square root of one plus the number of proposals already observed. **Evolutionary** starts with Sobol, then crosses two members of the best third and mutates each coordinate with probability 0.25.
- **Ablation** varies one coordinate at a time and evaluates endpoint combinations for temperature with Min-P, Top-P with Top-K, and repetition multiplier with DRY. Only varied coordinates use the search bounds. Unchanged controls retain the baseline values exactly.

## Resource allocation

Successive halving and Hyperband draw initial proposals from the seeded Sobol sequence. The scheduler consumes cumulative case counts and entering population sizes from `schedule(maxCases:)`. Reuse previous matched case results, rank on the same prefix within a rung and only advance the requested number of survivors. A halving bracket doubles case coverage each round up to integer rounding and discards the lower half. Hyperband selects the deepest bracket family that can fund a finalist for each bracket. It allocates extra candidates to approximate population weights of two to the bracket depth divided by depth plus one. Integer allocation gives approximate equal-resource brackets. Actual elapsed and token budgets remain the scheduler's responsibility.

Do not compare low-fidelity results from separate brackets as if the evaluation sets were identical. Compare finalists on the same full search set before independent validation. A search score, surrogate prediction or single favorable output cannot justify deployment.

## Verification

`TuningSearchTests` covers proposal replay through JSON, bounds, seed-insensitive deduplication, stratification, incompatible Mirostat dimensions, and budget conservation across brackets. These are algorithmic checks. Model-dependent conclusions require retained generation records and independent evaluation.
