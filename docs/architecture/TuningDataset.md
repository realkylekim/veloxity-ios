# Offline inference evaluation corpus

The corpus lives in `Intelligence/Runtime/TuningDataset.swift`. Version
`xythera-public-1` contains 144 original prompts. They are independent of the
active account, device language, personal chats, journal, memory store and
clipboard. All history turns are authored fixtures. No download or judge API
is needed.

## Partition contract

Each partition has 36 prompts. The search partition informs the proposal
algorithm. Validation compares the selected candidate with the baseline.
The held-out partition checks whether the result transfers to different items.
The regression partition exercises failure modes such as leading zeros,
nested objects, negative values, context switches and deliberate ambiguity.

A prompt ID consists of task, partition and a two-digit ordinal. The complete
item also records the corpus version, source, language or language pair,
difficulty (1 direct, 2 compositional, 3 long recall), system instruction,
alternating user and assistant history, final prompt, generation limit and
optional answer key. Language tags describe the authored item. A translated
app interface does not translate an experiment.

| Task | Items per partition | Output limit in tokens | Primary assessment |
| --- | ---: | ---: | --- |
| Math | 12 | 32 | Exact integer |
| Question answering | 3 | 32 | Exact retrieval, including delayed recall |
| Factual knowledge | 2 | 32 | Exact short answer |
| Logic | 2 | 32 | Single uppercase choice |
| Programming | 1 | 32 | Predicted output of a short Python expression |
| Completion | 1 | 32 | Missing case-sensitive keyword |
| Structured generation | 2 | 96 | JSON object equivalence |
| Tool calling | 1 | 96 | Exact tool name and argument object |
| Multi-agent reasoning | 1 | 32 | Single choice reconciling two stated constraints |
| Casual dialogue | 1 | 128 | Naturalness and relevance |
| Companion dialogue | 2 | 160 | Continuity, warmth and restraint |
| Personality | 1 | 160 | Persona and continuity |
| Humor | 1 | 96 | Timing, relevance and kindness |
| Creative writing | 1 | 192 | Originality and coherence |
| Emotional context | 1 | 128 | Attunement and respect |
| Spoken dialogue | 1 | 64 | Speakability and brevity |
| Translation | 1 | 96 | Fidelity, register and fluency |
| Summarization | 1 | 192 | Faithfulness, coverage and brevity |
| Long-form writing | 1 | 512 | Coherence, continuity and ending |

Each math partition includes English, Traditional Chinese, Spanish, Japanese
and French. Other tasks vary by partition. The companion items include
understated adult dialogue, interruptions and changes of topic. Delayed
recall spans 12 scripted exchanges. Its first user turn assigns one exhibit
a code. Eleven other exhibits introduce competing codes before the final
question. Measure actual prompt length from the runtime because the token
count depends on the tokenizer and chat template. No prompt exercises an
entire maximum context window by construction.

## Scoring and exclusions

Evaluator version `exact-blind-2` uses `TuningCase.evaluate(_:truncated:)` to trim outer whitespace and check for
empty text, generation cutoff, literal control markers, a verbatim copy of
the instruction and severe loops. A complete copied instruction is detected
case-insensitively only when it has at least 24 characters. The input to
this check is the visible response exposed by the runtime. Hidden or
previously stripped markers cannot be detected here.

The loop diagnostic lowercases the text, discards whitespace and counts
overlapping four-grapheme windows. The repeat fraction is one minus unique
windows divided by all windows. It is absent below four graphemes. The
rejection rule requires at least 48 graphemes and a repeat fraction of
0.75 or greater. This is a conservative screening heuristic. Intentional
refrains may trigger it. The evaluator also records the fraction of repeated
nonempty lines after trimming when at least two lines are present.
Neither measure estimates semantic redundancy or tokenizer-level repetition.

Objective scoring returns 1 for a correct, accepted answer and 0 otherwise.
A wrong integer receives zero even if it contains the correct digit sequence.
Math answers require ASCII decimal integers with no redundant leading zeros.
Choice questions require exactly A, B or C. Other short-answer keys are
case-sensitive and require a single line. Exact answer keys narrowly define
the requested format, so a semantically equivalent explanation can fail.

Structured and tool tasks compare decoded objects, accounting for key order,
array order, JSON types and values. A scanner detects duplicate keys and
trailing commas, and caps nesting at 16 levels. A schema mismatch rejects
the record. The reference defines exact key sets, integer-only numeric
positions, fixed array lengths and corresponding element types. A correct
schema with wrong values receives zero without a format rejection.
Generated code and tool
arguments are never executed. These tests measure response conformance.
They cannot demonstrate successful tool execution, compilation, or
collaboration among independent agents.

Open-ended answers always receive a null numeric value, including rejected
answers. Use blind paired review for these tasks. `TuningTask.rubric` gives
relative review priorities totaling ten per task. Reviewers should read
the full input and both answers, consider the leading dimensions first
and record a tie when neither response has a meaningful advantage. These
priorities guide review only. The software does not infer fluency, emotional
appropriateness, romance, humor or factual confidence from response length
or word variety.

## Reproduction and limits

Archive the full case, dataset and evaluator versions, weights digest,
runtime, seed, effective settings and unedited visible output for each arm.
Keep the two arms paired by case and seed. Report the number of distinct
prompts separately from the number of generated outputs. A lost history
turn invalidates a recall comparison. Retain format failures and rejected
outputs in the record. Omitting them biases observed quality upward.

The corpus is a compact diagnostic suite. In particular, one prompt per
partition cannot establish broad task quality. Repeating a seed does not
create a new independent prompt. The held-out prompts are published in
source, so a team that has used them to adjust its search should retire
that evaluation and prepare a fresh version before making a new claim.
No population-level claim about language proficiency or personality follows
from this suite.

Run `TuningDatasetTests` in the ChatTests target for partition integrity,
reference replay, strict answer formats, JSON handling and subjective-score
isolation. A new fixture, answer, split or generation limit requires a
dataset version change. A scoring change requires an evaluator version change.

A separately selected single-task JSON corpus is supported for offline experiments. See the [import schema and eligibility rules](InferenceOptimization.md#fixed-point-ab-testing-and-imported-cases). A custom snapshot cannot substitute for any shipped release-gate cases.
