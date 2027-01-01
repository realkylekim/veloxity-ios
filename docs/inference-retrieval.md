# On-device retrieval and embedding reuse

## What gets reused

Each `EvidenceDesk` owns one in-memory `RetrievalCache`. Reading, comparing, verifying and summarizing sources for one answer can reuse it. A separate desk starts empty, including for temporary chats. The search tools still perform their normal authorization and page reads. A canonical web address is a lookup key for a result or source number. Citations retain the actual address, article path and passage that were read. A new page body is ranked from its current parts. Redirects and changed query parameters still go through the normal source checks.

BM25 term bags are keyed by a SHA-256 digest of each exact UTF-8 paragraph. The cache clears at 512 bags or a 2 MiB estimated cost. Vector entries have a separate 512-entry bound. A vector key covers the actual input after the existing 600-character limit and whitespace normalization. A hit requires the same embedding identifier, revision, dimension, token capacity and pooling version. The shared actor retains loaded language models only. Its batches serialize up to eight independent predictions per actor hop and recheck cancellation between inputs. Apple’s [Natural Language contextual embedding API](https://developer.apple.com/documentation/naturallanguage/nlcontextualembedding) accepts one string per prediction. There is no assumed hardware batch, observed ANE placement or calibrated energy figure.

For offline libraries, title variants and the question embedding are prepared once per lookup across libraries. Article leads use the same bounded embedding batches. For passages, semantic reranking covers the existing 24 lexical candidates. [Reciprocal rank fusion](https://cormack.uwaterloo.ca/cormacksigir09-rrf.pdf) with k = 60 combines positive BM25 and comparable cosine rankings above 0.5. The evidence score remains separate for citation thresholds. Missing assets or incomparable model revisions preserve lexical ranking. Study multilingual model availability in [Apple’s WWDC session](https://developer.apple.com/videos/play/wwdc2023/10042/). Moving to a dedicated [ANE-optimized transformer](https://machinelearning.apple.com/research/neural-engine-transformers) would need compatible embedding weights, a new fingerprint, an index migration, quality comparisons and device placement traces.

For personal indexing, each authorized source uses a separate cache. The existing encrypted shelves store model and input fingerprints with the vector. File extraction is reused only after accessing the security-scoped URL and hashing the full current file, parser version and format. An incomplete set of stored chunks forces extraction. Renamed files and shifted chunks retain their own provenance and can reuse matching embeddings. Changed embedding input under a fixed title now invalidates vectors. Unchanged personal vectors need only a model metadata check. A stale photo embedding can be refreshed from previously authorized text without repeating image recognition. The source grant is rechecked after encoding and the enabled mode and surviving document bookmarks are checked when committing. No user data or query cache is added to shared model state or cloud storage.

## Local measurement

Five paired runs on Apple M4 Max, macOS 27.3, Xcode 27.2, Swift `-O`, English contextual embeddings revision 1, 512 dimensions. Each process warmed the model before timing. It ranked the same 24 synthetic paragraphs 20 times for one question, editing one paragraph before call 11. The columns report medians across processes.

| Configuration | First rank ms | Rank after edit ms | 20 calls ms | Successful predictions |
| --- | ---: | ---: | ---: | ---: |
| Workspace snapshot before edits | 260.47 | 280.27 | 5,456.27 | uninstrumented |
| Updated implementation with a fresh cache per call | 257.17 | 261.58 | 5,281.51 | 500 |
| Updated implementation with one desk cache | 256.12 | 10.85 | 268.47 | 26 |

Across all five shared-cache runs, each process had 474 vector hits and reused 455 of 480 paragraph term bags. All three variants returned paragraph zero as the first result in every trial. This workload isolates repeated work within an answer. It does not establish general retrieval quality, iPhone power savings or improvements to 4B model decode. The small fresh-cache difference includes scheduling noise and multiple algorithm changes.

From the project root, use a saved copy of the original `Intelligence` directory as `BEFORE` for the optional baseline. No network, personal files, or model downloads are required if English assets are installed.

```bash
run=$(mktemp -d)
swiftc -O Intelligence/{Browser/PageReading,Personal/Meaning}.swift \
  Scripts/inference/retrieval_benchmark.swift -o "$run/current"
"$run/current" --fresh
"$run/current"
swiftc -O -D ORIGINAL "$BEFORE"/{Browser/PageReading,Personal/Meaning}.swift \
  Scripts/inference/retrieval_benchmark.swift -o "$run/original"
"$run/original"
```

Capture `Retrieval / Embedding` signposts to inspect the actual prediction work. Use `SearchTruthTests` for isolation, changed input, stale model fingerprints, incomplete document chunks, citation identity, rank fusion and cancellation.
