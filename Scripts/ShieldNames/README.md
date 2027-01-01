# ShieldNames

Trains the small word model of the Privacy Shield (`Resources/Models/ShieldNameModel.mlmodel`). It marks people, companies and
addresses. It runs on the Mac, needs no network and no real data: every sentence is generated from separate lists of names,
streets and business forms in 13 languages.

```sh
mkdir -p build/shield-names/Model && cd build/shield-names
swiftc -O -swift-version 5 ../../Intelligence/Providers/Shield/ShieldTokens.swift ../../Intelligence/Providers/Shield/ShieldLexicon.swift ../../Scripts/ShieldNames/*.swift -o train
./train
```

Copy the `.mlmodel` it writes over the one in Resources and run the Shield tests. Training varies a little from run to run.

## How good it is

The rules and the model were improved with two collections. On those they look nearly perfect, which says little:

| Collection the rules were made with | Before | Now |
|---|---:|---:|
| Names, exact of 286 | 202 | 284 |
| All kinds, exact of 104 | 100 | 104 |

What counts is a third collection of 650 sentences, written by somebody who never saw the detector, and only ever counted. A name
is "visible" when a single letter of it is left.

| Blind collection, automatic mode | Before | Now |
|---|---:|---:|
| Visible names, all kinds | 252 of 551 (46 %) | 166 of 551 (30 %) |
| People | 92 of 284 | 38 of 284 (13 %) |
| Addresses | 45 of 109 | 27 of 109 (25 %) |
| Companies | 115 of 158 | 101 of 158 (64 %) |
| Calm sentences touched | 46 of 260 | 37 of 260 (14 %) |

The strict mode leaves 152 visible and touches 89 of the 260 calm sentences. Companies without a legal form or a word such as
"work at" in front are the weak spot, and Hebrew is the weakest language (26 of 43 visible). Mail addresses, phone numbers, cards,
keys and other things with a form of their own do not depend on this model.

Do not tune against the blind collection. Once its misses have been read it is an ordinary one, and a new one has to be written.
